#!/bin/bash

# Seals a file or folder into one age-encrypted tar, for what must not be read
# if it leaks or syncs somewhere by mistake (the backups skill: encrypt before it
# leaves the machine). Except under --public-only, the archive is decrypted
# again and hashed against the tar that went in before anything is reported
# as sealed, so a sealed file is known to open.
#
#   seal.sh PATH            -> PATH.tar.age beside PATH; PATH is left alone
#   seal.sh --remove PATH   -> the same, then PATH is deleted once it checks out
#   seal.sh --open FILE.tar.age [DIR]   -> unpacks into DIR (default: beside FILE)
#   seal.sh --public-only PATH          -> seals without the secret key, for
#                                          runs nobody is there to unlock
#
# --remove uses rm, not the Trash: the Trash would keep the very plaintext
# this is meant to get rid of.
#
# The archive carries a contents list (each file's size, mtime and sha256)
# inside the encryption, so file names never sit beside it in the clear.
# --open compares what is on disk afterwards with that list and names each
# file that differs; a file kept because it was already there is one. Any
# difference exits 1 once all is unpacked; an archive with no list exits 0.
#
# --public-only trusts age and checks only what can be checked without
# decrypting: age and tar succeeded and the file starts with age's header. It
# never derives the public key from the secret one, and it never removes PATH:
# nothing has shown the file opens. Keep the tar sha256 it prints; --open
# prints the same hash for what it unpacked, and only a match shows it opens.
#
# Sealing needs only the public key. The check and --open need the secret one,
# which can stay in a password manager and reach age on stdin, never a file:
#   SEAL_RECIPIENT      the age1... public key, or else
#   SEAL_RECIPIENTS     a file of them (default ~/.local/share/age/recipients.txt)
#   SEAL_IDENTITY_CMD   a command printing the secret key (e.g. bw get notes ITEM)
#   SEAL_IDENTITY       or a key file (default ~/.local/share/age/key.txt)
# Both stay outside ~/.config, which is this repo's config/: a key there would
# sit in a git working tree.

set -euo pipefail

identity="${SEAL_IDENTITY:-$HOME/.local/share/age/key.txt}"
recipients="${SEAL_RECIPIENTS:-$HOME/.local/share/age/recipients.txt}"
nl=$'\n'

die() {
    echo "seal: $*" >&2
    exit 1
}

need_identity() {
    [ -n "${SEAL_IDENTITY_CMD:-}" ] || [ -r "$identity" ] ||
        die "no secret key: set SEAL_IDENTITY_CMD, or make $identity with age-keygen -o"
}

# age -d FILE with the secret key; from SEAL_IDENTITY_CMD it arrives on stdin.
decrypt() {
    if [ -n "${SEAL_IDENTITY_CMD:-}" ]; then
        bash -c "$SEAL_IDENTITY_CMD" | age -d -i - "$1"
    else
        age -d -i "$identity" "$1"
    fi
}

# The one public key --public-only seals to: the recipients file's single key,
# or SEAL_RECIPIENT, and they must agree when both are set. A run nobody
# watches must not fall back to some other key, or to none: a file sealed to
# the wrong key looks fine until the day it will not open.
pinned_recipient() {
    local key="${SEAL_RECIPIENT:-}" keys
    if [ -s "$recipients" ]; then
        keys=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$recipients" | tr -d ' \t\r' || true)
        [ -n "$keys" ] || die "$recipients holds no key"
        [ "$(printf '%s\n' "$keys" | wc -l | tr -d ' ')" -eq 1 ] ||
            die "$recipients must hold exactly one key for --public-only"
        [ -z "$key" ] || [ "$key" = "$keys" ] ||
            die "SEAL_RECIPIENT differs from the key in $recipients"
        key="$keys"
    fi
    [ -n "$key" ] || die "--public-only needs the public key: set SEAL_RECIPIENT or write it to $recipients"
    case "$key" in
        age1*) ;;
        *) die "the public key is not an age1... key" ;;
    esac
    printf '%s\n%s\n' -r "$key"
}

# Prints the two words age takes to name the public key.
recipient_args() {
    if [ -n "${SEAL_RECIPIENT:-}" ]; then
        printf '%s\n%s\n' -r "$SEAL_RECIPIENT"
    elif [ -s "$recipients" ]; then
        printf '%s\n%s\n' -R "$recipients"
    else
        local pub
        if [ -n "${SEAL_IDENTITY_CMD:-}" ]; then
            pub=$(bash -c "$SEAL_IDENTITY_CMD" | age-keygen -y) || return 1
        else
            pub=$(age-keygen -y "$identity") || return 1
        fi
        [ -n "$pub" ] || return 1
        printf '%s\n%s\n' -r "$pub"
    fi
}

# The tar member that holds the contents list, beside "./BASE" at the top.
list_member=.seal-contents

# The contents list: its shape is decided here and nowhere else, so the list
# sealed in the archive and the one made from what --open unpacked compare
# line for line. A header, then one line per entry at or below BASE, sorted:
#   TYPE  PATH  SIZE  MTIME  SHA256        (tab-separated)
# TYPE is f (file), d (folder), l (link, its target in the SHA256 column) or o.
# A folder has no size or mtime ("-"): tar does not promise to restore a
# folder's mtime, and a list that always differs would teach people to skip it.
# PATH is relative to PARENT, with "\", tab and newline escaped.
# perl, because BSD and GNU find, stat and sha256 tools print these apart.
#   list PARENT BASE [hash]   without "hash", only the first four columns:
#                             enough to see a write, without reading it all again
#   compare SEALED ONDISK     names what differs; exits 1 if anything does
#   base SEALED               the BASE the list was made for
contents_list() {
    perl -e '
        use strict;
        use warnings;
        my $header = "#seal-contents v1";
        sub esc { my $s = shift; $s =~ s/([\\\t\n])/$1 eq "\t" ? "\\t" : $1 eq "\n" ? "\\n" : "\\\\"/ge; $s }
        sub unesc { my $s = shift; $s =~ s/\\(.)/$1 eq "t" ? "\t" : $1 eq "n" ? "\n" : $1/ge; $s }
        sub load {
            my %e;
            open(my $fh, "<", $_[0]) or die "seal: cannot read $_[0]\n";
            while (<$fh>) {
                chomp;
                next if /^#/;
                my ($type, $path, @rest) = split /\t/, $_, -1;
                # File::Find calls a lone file "./NAME", but a folder "NAME".
                $path =~ s{^\./}{};
                $e{$path} = [$type, @rest];
            }
            return \%e;
        }
        my $mode = shift;
        if ($mode eq "list") {
            require File::Find;
            require Digest::SHA;
            my ($parent, $base, $hash) = @ARGV;
            chdir $parent or die "seal: cannot enter $parent\n";
            my %line;
            File::Find::find({ no_chdir => 1, wanted => sub {
                my $n = $File::Find::name;
                my @s = lstat($n) or return;
                my @f;
                if (-l _) {
                    @f = ("l", "-", "-", esc(readlink($n) // ""));
                } elsif (-d _) {
                    @f = ("d", "-", "-", "-");
                } elsif (-f _) {
                    my $sha = "-";
                    $sha = Digest::SHA->new(256)->addfile($n, "b")->hexdigest if $hash;
                    @f = ("f", $s[7], $s[9], $sha);
                } else {
                    @f = ("o", "-", "-", "-");
                }
                pop @f unless $hash;
                $line{esc($n)} = join("\t", $f[0], esc($n), @f[1 .. $#f]);
            }}, $base);
            print "$header\n";
            print "$line{$_}\n" for sort keys %line;
        } elsif ($mode eq "compare") {
            my ($sealed, $disk) = (load($ARGV[0]), load($ARGV[1]));
            my @col = ("type", "size", "mtime", "sha256");
            my %all = (%$sealed, %$disk);
            my $n = 0;
            for my $p (sort keys %all) {
                if (!$sealed->{$p}) {
                    print "  not in the sealed list: $p\n";
                } elsif (!$disk->{$p}) {
                    print "  missing: $p\n";
                } else {
                    my @d = grep { ($sealed->{$p}[$_] // "") ne ($disk->{$p}[$_] // "") } 0 .. $#col;
                    next unless @d;
                    print "  changed (", join(", ", @col[@d]), "): $p\n";
                }
                $n++;
            }
            exit($n ? 1 : 0);
        } elsif ($mode eq "base") {
            my ($base) = grep { !m{/} } keys %{ load($ARGV[0]) };
            $base = unesc($base // "");
            die "seal: the contents list names no folder or file\n"
                if $base eq "" || $base eq "." || $base eq ".." || $base =~ m{/};
            print $base;
        } else {
            die "seal: contents_list: unknown mode $mode\n";
        }
    ' "$@"
}

gnu_tar() {
    case "$(tar --version 2>/dev/null)" in
        *'GNU tar'*) ;;
        *) return 1 ;;
    esac
}

# tar, taking each name as it is spelled. GNU tar otherwise reads "\141" in a
# name it is given as "a", and would seal another file than the one removed.
literal_tar() {
    if gnu_tar; then
        tar --no-unquote "$@"
    else
        tar "$@"
    fi
}

# GNU tar counts a file already there as an error under -k; bsdtar skips it.
keep_old_flag() {
    if gnu_tar; then
        echo --skip-old-files
    else
        echo -k
    fi
}

# Leaves the contents list out of what --open unpacks, and only the top-level
# one: bsdtar matches an exclude at any depth unless it starts with "^", and
# GNU tar takes that "^" literally.
skip_list_flag() {
    if gnu_tar; then
        echo "--exclude=./$list_member"
    else
        echo "--exclude=^./$list_member"
    fi
}

# sha256sum on Linux, shasum on macOS; an empty hash never matches below.
hash_stream() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | cut -d' ' -f1
    else
        shasum -a 256 | cut -d' ' -f1
    fi
}

# A file already there is kept, never replaced by the sealed copy's older
# version. The tar sha256 printed is the one sealing printed, when it opens to
# what went in.
open_sealed() {
    local file="$1" dir="${2:-}" t
    [ -f "$file" ] || die "no file $file"
    if [ -z "$dir" ]; then
        dir=$(dirname -- "$file" && printf x)
        dir=${dir%x}
        dir=${dir%"$nl"}
    fi
    need_identity
    mkdir -p -- "$dir"
    t=$(mktemp -d)
    mkfifo "$t/tar" "$t/list"
    hash_stream <"$t/tar" >"$t/hash" &
    # The contents list comes out of the same stream into $t, never into DIR.
    # An archive sealed before there was a list has none; tar's complaint
    # about that is not an error here.
    { literal_tar -x -f - -C "$t" "./$list_member" 2>/dev/null || true; cat >/dev/null; } <"$t/list" &
    # tar may stop at its end marker before the stream ends; the rest is
    # drained so the hash covers all of it and tee never gets SIGPIPE.
    if ! decrypt "$file" | tee "$t/tar" "$t/list" |
        { literal_tar -x "$(keep_old_flag)" "$(skip_list_flag)" -f - -C "$dir" && cat >/dev/null; }; then
        wait || true
        rm -rf "$t"
        die "could not open $file"
    fi
    wait
    echo "opened: $file -> $dir (tar sha256 $(cat "$t/hash"))"
    local differs=0
    report_contents "$t/$list_member" "$dir" || differs=1
    rm -rf "$t"
    return "$differs"
}

# Compares what DIR now holds with the contents list sealed in the archive;
# returns 1 if anything differs, so a script calling --open can tell.
report_contents() {
    local sealed="$1" dir="$2" base n
    if [ ! -s "$sealed" ]; then
        echo "contents: no contents list in this archive (sealed before seal.sh kept one); nothing compared"
        return 0
    fi
    base=$(contents_list base "$sealed" && printf x) || die "could not read the contents list"
    base=${base%x}
    contents_list list "$dir" "$base" hash >"$sealed.disk" || die "could not list what was unpacked"
    if contents_list compare "$sealed" "$sealed.disk" >"$sealed.diff"; then
        n=$(grep -vc '^#' "$sealed" || true)
        echo "contents: all $n entries match the sealed list"
    else
        echo "contents: $dir differs from the sealed list:"
        cat "$sealed.diff"
        return 1
    fi
}

# Removes only the temporary directory and scratch file this run created.
cleanup() {
    if [ -n "${tmp:-}" ]; then
        rm -rf -- "$tmp"
    fi
    if [ -n "${part:-}" ]; then
        rm -f -- "$part"
    fi
}

# Moves SRC to DST without overwriting an existing DST, returning 2 if DST
# already exists. Hard-link + unlink is atomic on POSIX filesystems, refuses
# an existing file, symlink or directory alike, and reports collision unlike
# mv -n (which can exit 0 on collision). When link() fails with anything other
# than EEXIST (for example on a network mount or filesystem without hard
# links), falls back to claiming DST with O_WRONLY|O_CREAT|O_EXCL and renaming
# SRC over that empty file.
publish_part() {
    perl -e '
        use strict;
        use warnings;
        use Errno qw(EEXIST);
        use Fcntl qw(O_WRONLY O_CREAT O_EXCL);
        my ($src, $dst) = @ARGV;
        if (link($src, $dst)) {
            unlink($src) or die "seal: could not remove $src: $!\n";
            exit 0;
        }
        exit 2 if $! == EEXIST;
        my $fh;
        if (!sysopen($fh, $dst, O_WRONLY | O_CREAT | O_EXCL, 0600)) {
            exit 2 if $! == EEXIST;
            die "seal: could not move $src to $dst: $!\n";
        }
        close($fh);
        if (!rename($src, $dst)) {
            my $err = $!;
            unlink($dst);
            $! = $err;
            die "seal: could not move $src to $dst: $err\n";
        }
        exit 0;
    ' -- "$1" "$2"
}

# Prints the absolute path of DIR, with an "x" after it that keeps $(...) from
# dropping newlines at the end of a name. -P, because without it cd shortens
# "LINK/.." to the folder LINK is in, while every other command follows LINK
# first. "./", because cd takes a bare "-" as the previous folder.
resolve_dir() {
    local dir="$1"
    case "$dir" in
        /*) ;;
        *) dir="./$dir" ;;
    esac
    CDPATH='' cd -P -- "$dir" && pwd -P && printf x
}

# MODE is check (decrypt it again), remove (check, then delete PATH) or
# public (no secret key; PATH is never deleted).
seal() {
    local path="$1" mode="$2" abs parent base out fifo hash_in hash_back hash_out rargs rflag rvalue rc
    while [ "$path" != / ] && [ "${path%/}" != "$path" ]; do
        path="${path%/}"
    done
    # A link would be sealed as a link and rm would drop only the link,
    # leaving the plaintext it points to.
    [ ! -L "$path" ] || die "$path is a symlink; seal what it points to"
    [ -e "$path" ] || die "no file or folder $path"
    # Absolute and resolved, so "." or ".." names the folder itself and the
    # sealed file lands beside it, not inside the tree being read.
    if [ -d "$path" ]; then
        abs=$(resolve_dir "$path")
        abs=${abs%x}
        abs=${abs%"$nl"}
        parent="${abs%/*}"
        parent="${parent:-/}"
        base="${abs##*/}"
    else
        case "$path" in
            */*)
                parent="${path%/*}"
                parent="${parent:-/}"
                base="${path##*/}"
                ;;
            *)
                parent=.
                base="$path"
                ;;
        esac
        parent=$(resolve_dir "$parent")
        parent=${parent%x}
        parent=${parent%"$nl"}
        abs="${parent%/}/$base"
    fi
    [ -n "$base" ] || die "will not seal /"
    [ "$base" != "$list_member" ] || die "$list_member is the name seal.sh keeps its contents list under"
    out="${parent%/}/$base.tar.age"
    [ ! -e "$out" ] && [ ! -L "$out" ] || die "$out already exists"
    if [ "$mode" = public ]; then
        rargs=$(pinned_recipient)
    else
        need_identity
        rargs=$(recipient_args) || die "no public key: set SEAL_RECIPIENT or write it to $recipients"
    fi
    rflag=${rargs%%$'\n'*}
    rvalue=${rargs#*$'\n'}

    # Globals, not locals: the EXIT trap runs after this function has
    # returned, and an interrupted run must not leave a half-written file.
    # mktemp gives each run its own scratch file, so a pre-existing "$out.part"
    # or another run's scratch file is never overwritten or removed.
    tmp=""
    part=""
    trap cleanup EXIT
    tmp=$(mktemp -d)
    part=$(mktemp "$out.part.XXXXXX")
    # One tar stream, hashed on its way into age: a second tar of the same
    # folder is not promised to come out byte for byte the same. "./" keeps a
    # name that starts with "-" from being read as an option.
    fifo="$tmp/tar"
    mkfifo "$fifo"
    contents_list list "$parent" "$base" hash >"$tmp/$list_member" ||
        die "could not list $abs; it is untouched"
    hash_stream <"$fifo" >"$tmp/in" &
    # The sealed bytes are hashed on their way to disk too: the file sha256 is
    # what a copy elsewhere (an upload, a download back) is compared with.
    if ! literal_tar -cf - -C "$parent" "./$base" -C "$tmp" "./$list_member" | tee "$fifo" | age "$rflag" "$rvalue" |
        tee "$part" | hash_stream >"$tmp/out"; then
        wait || true
        die "could not seal $abs"
    fi
    wait
    hash_in=$(cat "$tmp/in")
    hash_out=$(cat "$tmp/out")
    [ -n "$hash_in" ] && [ -n "$hash_out" ] || die "could not hash $abs; it is untouched"
    if [ "$mode" = public ]; then
        [ "$(head -c 21 "$part")" = "age-encryption.org/v1" ] ||
            die "the sealed copy does not start with an age header; $abs is untouched"
    else
        hash_back=$(decrypt "$part" | hash_stream) || hash_back=""
        [ "$hash_in" = "$hash_back" ] ||
            die "the sealed copy did not decrypt to what went in; $abs is untouched"
    fi
    rc=0
    publish_part "$part" "$out" || rc=$?
    if [ "$rc" -eq 2 ]; then
        die "$out already exists"
    elif [ "$rc" -ne 0 ]; then
        exit "$rc"
    fi
    part=""
    path="$abs"
    if [ "$mode" = public ]; then
        # Not opened yet: the tar hash is what a later --open must reproduce.
        echo "sealed, not yet opened: $path -> $out (tar sha256 $hash_in, file sha256 $hash_out)"
    else
        echo "sealed: $path -> $out (tar sha256 $hash_in, file sha256 $hash_out)"
    fi
    if [ "$mode" = remove ]; then
        # The archive is on disk before its plaintext goes.
        sync
        if ! contents_list list "$parent" "$base" | cmp -s - <(cut -f1-4 "$tmp/$list_member"); then
            die "$abs changed while it was sealed; kept it (the sealed copy is $out)"
        fi
        rm -rf -- "$path"
        echo "removed: $path"
    fi
}

command -v age >/dev/null 2>&1 || die "age is not installed (brew install age)"

case "${1:-}" in
    --open)
        shift
        [ $# -ge 1 ] && [ $# -le 2 ] || die "usage: seal.sh --open FILE.tar.age [DIR]"
        open_sealed "$@"
        ;;
    --remove)
        shift
        [ $# -eq 1 ] || die "usage: seal.sh --remove PATH"
        seal "$1" remove
        ;;
    --public-only)
        shift
        [ $# -eq 1 ] || die "usage: seal.sh --public-only PATH"
        seal "$1" public
        ;;
    -h | --help)
        sed -n '3,37p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    "")
        die "usage: seal.sh [--remove | --public-only] PATH | --open FILE.tar.age [DIR]"
        ;;
    *)
        [ $# -eq 1 ] || die "usage: seal.sh [--remove | --public-only] PATH"
        seal "$1" check
        ;;
esac
