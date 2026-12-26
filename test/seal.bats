#!/usr/bin/env bats

# Tests for bin/seal.sh. `age` and `age-keygen` are stubs (CI does not install
# age): "encryption" is a header line, so what is checked is the script's own
# part, the tar in, the round trip, and that nothing is removed unless the
# sealed copy opens to the same bytes.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$REPO_ROOT/bin/seal.sh"
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/bin" "$TMP/work/album/inner"
  cat >"$TMP/bin/age-keygen" <<'STUB'
#!/bin/bash
[ "$1" = -y ] && [ -r "$2" ] && { echo age1stubrecipient; exit 0; }
[ "$1" = -y ] && [ $# -eq 1 ] && grep -q AGE-SECRET-KEY && { echo age1fromstdin; exit 0; }
exit 1
STUB
  cat >"$TMP/bin/age" <<'STUB'
#!/bin/bash
wait_for() {
  local f="$1" alt="${2:-}" i=0
  while [ ! -e "$f" ] && { [ -z "$alt" ] || [ ! -e "$alt" ]; } && [ "$i" -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
  done
}
if [ "$1" = -d ]; then
  # age -d -i IDENTITY FILE; "-i -" reads the key from stdin.
  if [ "$3" = - ]; then grep -q AGE-SECRET-KEY || exit 1; fi
  [ -z "${STUB_DEC_TOUCH:-}" ] || : >"$STUB_DEC_TOUCH"
  [ -z "${STUB_DEC_WAIT:-}" ] || wait_for "$STUB_DEC_WAIT"
  tail -n +2 "$4"
  [ "${STUB_CORRUPT:-0}" = 1 ] && printf x
  exit 0
fi
# age -r RECIPIENT, ciphertext on stdout behind age's own header line.
[ "${STUB_FAIL:-0}" = 1 ] && { cat >/dev/null; exit 1; }
[ "${STUB_NO_HEADER:-0}" = 1 ] && { cat; exit 0; }
[ -z "${STUB_ENC_WAIT_BEFORE:-}" ] || wait_for "$STUB_ENC_WAIT_BEFORE" "${STUB_ENC_ABORT:-}"
echo "age-encryption.org/v1 stub-age $1 $2${STUB_HEADER_NOTE:+ $STUB_HEADER_NOTE}"
[ -z "${STUB_ENC_TOUCH:-}" ] || : >"$STUB_ENC_TOUCH"
[ -z "${STUB_ENC_WAIT_AFTER:-}" ] || wait_for "$STUB_ENC_WAIT_AFTER" "${STUB_ENC_ABORT:-}"
cat
# A file appearing in the folder while it is being sealed. Only once stdin has
# ended, so tar is done reading the folder: written earlier, GNU tar sometimes
# sees the change itself and stops before there is a sealed copy to keep.
[ -z "${STUB_WRITE_DURING:-}" ] || echo late >"$STUB_WRITE_DURING"
STUB
  chmod +x "$TMP/bin/age" "$TMP/bin/age-keygen"
  export PATH="$TMP/bin:$PATH"
  # Never the developer's own keys: a real recipients file or SEAL_RECIPIENT
  # in the shell would change which branch each test takes.
  unset SEAL_RECIPIENT SEAL_IDENTITY_CMD
  export SEAL_RECIPIENTS="$TMP/no-recipients"
  export SEAL_IDENTITY="$TMP/key.txt"
  echo AGE-SECRET-KEY-STUB >"$SEAL_IDENTITY"
  echo one >"$TMP/work/album/a.mp4"
  echo two >"$TMP/work/album/inner/b.jpg"
}

teardown() {
  cd "$BATS_TEST_DIRNAME"
  rm -rf "$TMP"
}

@test "a folder is sealed beside itself, left alone, and opens to the same files" {
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/album.tar.age" ]
  [ -d "$TMP/work/album" ]
  head -n 1 "$TMP/work/album.tar.age" | grep -q 'stub-age -r age1stubrecipient'
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  diff -r "$TMP/work/album" "$TMP/out/album"
}

@test "--remove deletes the original once the sealed copy checks out" {
  run "$SCRIPT" --remove "$TMP/work/album/"
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/album.tar.age" ]
  [ ! -e "$TMP/work/album" ]
}

@test "a sealed copy that does not open to the same bytes is thrown away, and nothing is removed" {
  STUB_CORRUPT=1 run "$SCRIPT" --remove "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ ! -e "$TMP/work/album.tar.age.part" ]
  [ -f "$TMP/work/album/a.mp4" ]
}

@test "an encryption failure leaves no file behind and the original in place" {
  STUB_FAIL=1 run "$SCRIPT" --remove "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ ! -e "$TMP/work/album.tar.age.part" ]
  [ -d "$TMP/work/album" ]
}

@test "an existing sealed file is never overwritten" {
  echo older >"$TMP/work/album.tar.age"
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ "$(cat "$TMP/work/album.tar.age")" = older ]
}

@test "without an identity nothing is written" {
  rm "$SEAL_IDENTITY"
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *age-keygen* ]]
  [ ! -e "$TMP/work/album.tar.age" ]
}

@test "a public key and a key command need no key file, and the key goes on stdin" {
  rm "$SEAL_IDENTITY"
  export SEAL_RECIPIENT=age1given SEAL_IDENTITY_CMD='echo AGE-SECRET-KEY-FROM-CMD'
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  head -n 1 "$TMP/work/album.tar.age" | grep -q 'stub-age -r age1given'
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  diff -r "$TMP/work/album" "$TMP/out/album"
}

@test "a key command that prints no key fails the check, and nothing is removed" {
  rm "$SEAL_IDENTITY"
  export SEAL_RECIPIENT=age1given SEAL_IDENTITY_CMD='echo locked'
  run "$SCRIPT" --remove "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ -d "$TMP/work/album" ]
}

@test "a key command that fails when no public key is given stops before anything is sealed" {
  rm "$SEAL_IDENTITY"
  export SEAL_IDENTITY_CMD='echo locked'
  run "$SCRIPT" --remove "$TMP/work/album"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no public key"* ]] || return 1
  [ ! -e "$TMP/work/album.tar.age" ]
  [ -d "$TMP/work/album" ]
}

@test "the recipients file is used when no public key is given" {
  rm "$SEAL_IDENTITY"
  printf 'age1fromfile\n' >"$TMP/recipients"
  export SEAL_RECIPIENTS="$TMP/recipients" SEAL_IDENTITY_CMD='echo AGE-SECRET-KEY-X'
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  head -n 1 "$TMP/work/album.tar.age" | grep -q "stub-age -R $TMP/recipients"
}

@test "a symlink is refused, so --remove cannot drop the link and leave the plaintext" {
  ln -s "$TMP/work/album" "$TMP/work/link"
  run "$SCRIPT" --remove "$TMP/work/link/"
  [ "$status" -ne 0 ]
  [ -L "$TMP/work/link" ]
  [ ! -e "$TMP/work/link.tar.age" ]
}

@test "\".\" seals the current folder beside it, not inside it" {
  cd "$TMP/work/album"
  run "$SCRIPT" .
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/album.tar.age" ]
  [ -z "$(find "$TMP/work/album" -name '*.tar.age*')" ]
}

@test "--open never replaces a file that is already there" {
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  echo edited >"$TMP/work/album/a.mp4"
  run "$SCRIPT" --open "$TMP/work/album.tar.age"
  [ "$status" -eq 1 ]
  [ "$(cat "$TMP/work/album/a.mp4")" = edited ]
}

@test "--open exits 1 when a kept file differs, and still unpacks the rest" {
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  echo edited >"$TMP/work/album/a.mp4"
  rm "$TMP/work/album/inner/b.jpg"
  run "$SCRIPT" --open "$TMP/work/album.tar.age"
  [ "$status" -eq 1 ]
  [[ "$output" == *"opened: "* ]]
  [[ "$output" == *"changed ("*"sha256): album/a.mp4"* ]]
  [ "$(cat "$TMP/work/album/inner/b.jpg")" = two ]
  [ "$(cat "$TMP/work/album/a.mp4")" = edited ]
}

@test "--remove keeps a folder that changed while it was being sealed" {
  STUB_WRITE_DURING="$TMP/work/album/new.jpg" run "$SCRIPT" --remove "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *changed* ]]
  [ -f "$TMP/work/album/new.jpg" ]
  [ -f "$TMP/work/album.tar.age" ]
}

@test "a key command alone is enough: the public key comes from it" {
  rm "$SEAL_IDENTITY"
  export SEAL_IDENTITY_CMD='echo AGE-SECRET-KEY-ONLY'
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  head -n 1 "$TMP/work/album.tar.age" | grep -q 'stub-age -r age1fromstdin'
}
@test "a name starting with - is sealed, not read as an option" {
  mkdir "$TMP/work/-notes"
  echo n >"$TMP/work/-notes/n.txt"
  run "$SCRIPT" "$TMP/work/-notes"
  [ "$status" -eq 0 ]
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/-notes.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  diff -r "$TMP/work/-notes" "$TMP/out/-notes"
}

@test "a broken key file is reported as such, before anything is written" {
  printf '#!/bin/bash\nexit 1\n' >"$TMP/bin/age-keygen"
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no public key"* ]]
  [ ! -e "$TMP/work/album.tar.age.part" ]
}

@test "an empty argument and an extra one are usage errors" {
  run "$SCRIPT" ""
  [ "$status" -ne 0 ]
  run "$SCRIPT" --open "$TMP/work/x.tar.age" "$TMP/out" extra
  [ "$status" -ne 0 ]
  [[ "$output" == *usage* ]]
}

@test "a single file is sealed too" {
  run "$SCRIPT" "$TMP/work/album/a.mp4"
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/album/a.mp4.tar.age" ]
}

@test "--public-only seals to the pinned key with no secret key at all, and keeps the original" {
  rm "$SEAL_IDENTITY"
  printf '# the one key\nage1pinned\n' >"$TMP/recipients"
  export SEAL_RECIPIENTS="$TMP/recipients"
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -eq 0 ]
  [[ "$output" == *"not yet opened"* ]]
  head -n 1 "$TMP/work/album.tar.age" | grep -q 'stub-age -r age1pinned'
  [ -f "$TMP/work/album/a.mp4" ]
  echo AGE-SECRET-KEY-STUB >"$SEAL_IDENTITY"
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  diff -r "$TMP/work/album" "$TMP/out/album"
}

@test "--public-only with no key file stops before writing, even when a secret key could make one" {
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *"needs the public key"* ]]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ ! -e "$TMP/work/album.tar.age.part" ]
}

@test "--public-only refuses a key file with no key, or with two" {
  export SEAL_RECIPIENTS="$TMP/recipients"
  printf '# nothing yet\n' >"$TMP/recipients"
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *"holds no key"* ]]
  printf 'age1one\nage1two\n' >"$TMP/recipients"
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *"exactly one"* ]]
  [ ! -e "$TMP/work/album.tar.age" ]
}

@test "--public-only refuses a SEAL_RECIPIENT that differs from the pinned key" {
  printf 'age1pinned\n' >"$TMP/recipients"
  export SEAL_RECIPIENTS="$TMP/recipients" SEAL_RECIPIENT=age1other
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *differs* ]]
  [ ! -e "$TMP/work/album.tar.age" ]
}

@test "--public-only throws away a file without an age header" {
  printf 'age1pinned\n' >"$TMP/recipients"
  export SEAL_RECIPIENTS="$TMP/recipients"
  STUB_NO_HEADER=1 run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *"age header"* ]]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ ! -e "$TMP/work/album.tar.age.part" ]
}

@test "--public-only takes SEAL_RECIPIENT alone as the pinned key" {
  rm "$SEAL_IDENTITY"
  export SEAL_RECIPIENT=age1given
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -eq 0 ]
  head -n 1 "$TMP/work/album.tar.age" | grep -q 'stub-age -r age1given'
}

@test "--public-only refuses a key that is not an age key" {
  export SEAL_RECIPIENT=ssh-ed25519
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not an age1"* ]]
  [ ! -e "$TMP/work/album.tar.age" ]
}

@test "--open prints the same tar hash sealing printed, and a corrupted one does not" {
  printf 'age1pinned\n' >"$TMP/recipients"
  export SEAL_RECIPIENTS="$TMP/recipients"
  run "$SCRIPT" --public-only "$TMP/work/album"
  [ "$status" -eq 0 ]
  sealed=$(sed -n 's/.*tar sha256 \([0-9a-f]*\),.*/\1/p' <<<"$output")
  [ -n "$sealed" ]
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tar sha256 $sealed"* ]]
  rm -rf "$TMP/out"
  mkdir "$TMP/out"
  STUB_CORRUPT=1 run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [[ "$output" != *"tar sha256 $sealed"* ]]
}

@test "a name starting with - given as is is still a path" {
  mkdir "$TMP/work/-draft"
  echo d >"$TMP/work/-draft/d.txt"
  cd "$TMP/work"
  run "$SCRIPT" -draft
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/-draft.tar.age" ]
}

@test "--public-only takes exactly one path" {
  run "$SCRIPT" --public-only
  [ "$status" -ne 0 ]
  run "$SCRIPT" --public-only "$TMP/work/album" extra
  [ "$status" -ne 0 ]
  [[ "$output" == *usage* ]]
}

@test "the contents list rides inside the archive, and --open checks every file against it" {
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  [ "$(ls "$TMP/work")" = "$(printf 'album\nalbum.tar.age')" ]
  tail -n +2 "$TMP/work/album.tar.age" | tar -xOf - ./.seal-contents >"$TMP/list"
  grep -q "^f	album/inner/b.jpg	4	[0-9]*	$(sha256sum <"$TMP/work/album/inner/b.jpg" | cut -d' ' -f1)$" "$TMP/list"
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [[ "$output" == *"contents: all 4 entries match"* ]]
  [ "$(ls -A "$TMP/out")" = album ]
}

@test "--open names each file that differs from the sealed list, or was not in it" {
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  echo edited >"$TMP/work/album/a.mp4"
  touch -t 200101010000 "$TMP/work/album/a.mp4"
  rm "$TMP/work/album/inner/b.jpg"
  echo new >"$TMP/work/album/c.txt"
  run "$SCRIPT" --open "$TMP/work/album.tar.age"
  [ "$status" -eq 1 ]
  [[ "$output" == *"differs from the sealed list"* ]]
  [[ "$output" == *"changed (size, mtime, sha256): album/a.mp4"* ]]
  [[ "$output" == *"not in the sealed list: album/c.txt"* ]]
  [[ "$output" != *"b.jpg"* ]]
}

@test "a name with a tab or a backslash goes through the list and still matches" {
  mkdir "$TMP/work/odd"
  echo t >"$TMP/work/odd/$(printf 'a\tb')"
  echo s >"$TMP/work/odd/c\\d"
  run "$SCRIPT" "$TMP/work/odd"
  [ "$status" -eq 0 ]
  tail -n +2 "$TMP/work/odd.tar.age" | tar -xOf - ./.seal-contents >"$TMP/list"
  grep -qF 'odd/a\tb' "$TMP/list"
  grep -qF 'odd/c\\d' "$TMP/list"
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/odd.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [[ "$output" == *"all 3 entries match"* ]]
}

@test "a file named like the list, deep in the folder, is still sealed and unpacked" {
  echo mine >"$TMP/work/album/inner/.seal-contents"
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/out/album/inner/.seal-contents")" = mine ]
  [[ "$output" == *"all 5 entries match"* ]]
}

@test "bsdtar too keeps a file named like the list, and leaves the list itself out" {
  command -v bsdtar >/dev/null || skip "bsdtar is not installed"
  printf '#!/bin/bash\nexec bsdtar "$@"\n' >"$TMP/bin/tar"
  chmod +x "$TMP/bin/tar"
  echo mine >"$TMP/work/album/inner/.seal-contents"
  run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/out/album/inner/.seal-contents")" = mine ]
  [ "$(ls -A "$TMP/out")" = album ]
  [[ "$output" == *"all 5 entries match"* ]]
}

@test "an archive sealed before the list existed still opens, and says nothing was compared" {
  { echo "age-encryption.org/v1 stub-age -r age1stubrecipient"; tar -cf - -C "$TMP/work" ./album; } >"$TMP/old.tar.age"
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/old.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no contents list"* ]]
  diff -r "$TMP/work/album" "$TMP/out/album"
}

@test "a pre-existing .part file is kept with its contents after a failed run" {
  echo keep >"$TMP/work/album.tar.age.part"
  STUB_FAIL=1 run "$SCRIPT" "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ -f "$TMP/work/album.tar.age.part" ]
  [ "$(cat "$TMP/work/album.tar.age.part")" = keep ]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ "$(ls -A "$TMP/work")" = "$(printf 'album\nalbum.tar.age.part')" ]
}

@test "a pre-existing .part folder is kept with its contents after a failed run" {
  mkdir "$TMP/work/album.tar.age.part"
  echo keep >"$TMP/work/album.tar.age.part/inside.txt"
  STUB_FAIL=1 run "$SCRIPT" "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ -d "$TMP/work/album.tar.age.part" ]
  [ "$(cat "$TMP/work/album.tar.age.part/inside.txt")" = keep ]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ "$(ls -A "$TMP/work")" = "$(printf 'album\nalbum.tar.age.part')" ]
}

@test "two runs sealing the same path at once: one seals, the other fails, and the archive opens" {
  mkdir "$TMP/sync"
  (
    rc=0
    STUB_HEADER_NOTE=longer-header \
      STUB_ENC_WAIT_BEFORE="$TMP/sync/enc2" \
      STUB_ENC_ABORT="$TMP/sync/done2" \
      STUB_DEC_TOUCH="$TMP/sync/dec1" \
      STUB_DEC_WAIT="$TMP/sync/done2" \
      "$SCRIPT" "$TMP/work/album" >"$TMP/run1.out" 2>&1 || rc=$?
    : >"$TMP/sync/done1"
    exit "$rc"
  ) 3>&- &
  p1=$!
  (
    rc=0
    STUB_ENC_TOUCH="$TMP/sync/enc2" \
      STUB_ENC_WAIT_AFTER="$TMP/sync/dec1" \
      STUB_ENC_ABORT="$TMP/sync/done1" \
      "$SCRIPT" "$TMP/work/album" >"$TMP/run2.out" 2>&1 || rc=$?
    : >"$TMP/sync/done2"
    exit "$rc"
  ) 3>&- &
  p2=$!
  s1=0
  wait "$p1" || s1=$?
  s2=0
  wait "$p2" || s2=$?
  if [ "$s1" -eq 0 ]; then
    [ "$s2" -ne 0 ]
  else
    [ "$s2" -eq 0 ]
  fi
  [ "$(ls -A "$TMP/work")" = "$(printf 'album\nalbum.tar.age')" ]
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  diff -r "$TMP/work/album" "$TMP/out/album"
}

@test "a file whose name ends in a newline is sealed under its real name, leaving the file without one alone" {
  nl=$'\n'
  echo plain >"$TMP/work/note"
  echo trailing >"$TMP/work/note$nl"
  run "$SCRIPT" --remove "$TMP/work/note$nl"
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/note" ]
  [ "$(cat "$TMP/work/note")" = plain ]
  [ ! -e "$TMP/work/note.tar.age" ]
  [ ! -e "$TMP/work/note$nl" ]
  [ -f "$TMP/work/note$nl.tar.age" ]
  mkdir "$TMP/out"
  tail -n +2 "$TMP/work/note$nl.tar.age" | tar -xf - -C "$TMP/out"
  [ "$(cat "$TMP/out/note$nl")" = trailing ]
}

@test "a folder whose name ends in a newline is sealed under its real name, leaving the folder without one alone" {
  nl=$'\n'
  mkdir "$TMP/work/album$nl"
  echo trailing >"$TMP/work/album$nl/c.txt"
  run "$SCRIPT" --remove "$TMP/work/album$nl"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/album" ]
  [ "$(cat "$TMP/work/album/a.mp4")" = one ]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ ! -e "$TMP/work/album$nl" ]
  [ -f "$TMP/work/album$nl.tar.age" ]
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album$nl.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/out/album$nl/c.txt")" = trailing ]
}

@test "a file inside a folder whose name ends in a newline leaves the sibling folder without one alone" {
  nl=$'\n'
  mkdir "$TMP/work/box" "$TMP/work/box$nl"
  echo plain >"$TMP/work/box/f.txt"
  echo trailing >"$TMP/work/box$nl/f.txt"
  run "$SCRIPT" --remove "$TMP/work/box$nl/f.txt"
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/box/f.txt" ]
  [ "$(cat "$TMP/work/box/f.txt")" = plain ]
  [ ! -e "$TMP/work/box/f.txt.tar.age" ]
  [ ! -e "$TMP/work/box$nl/f.txt" ]
  [ -f "$TMP/work/box$nl/f.txt.tar.age" ]
}

@test "without hard links, a folder is sealed and opens, and an existing archive is kept" {
  REAL_PERL=$(command -v perl)
  export REAL_PERL
  cat >"$TMP/bin/perl" <<'STUB'
#!/bin/bash
if [ "${1:-}" = -e ]; then
  exec "$REAL_PERL" -e 'BEGIN {
    require Errno;
    *CORE::GLOBAL::link = sub ($$) {
      if ($ENV{STUB_LINK_TOUCH}) { open my $f, ">", $ENV{STUB_LINK_TOUCH}; }
      $! = Errno::EOPNOTSUPP();
      0;
    };
    if ($ENV{STUB_RENAME_FAIL}) {
      *CORE::GLOBAL::rename = sub ($$) { $! = Errno::EACCES(); 0 };
    }
  }' "$@"
fi
exec "$REAL_PERL" "$@"
STUB
  chmod +x "$TMP/bin/perl"

  STUB_LINK_TOUCH="$TMP/link-called" run "$SCRIPT" "$TMP/work/album"
  [ "$status" -eq 0 ]
  [ -e "$TMP/link-called" ]
  [ -f "$TMP/work/album.tar.age" ]
  [ "$(ls -A "$TMP/work")" = "$(printf 'album\nalbum.tar.age')" ]
  mkdir "$TMP/out"
  run "$SCRIPT" --open "$TMP/work/album.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  diff -r "$TMP/work/album" "$TMP/out/album"

  rm "$TMP/work/album.tar.age" "$TMP/link-called"
  STUB_LINK_TOUCH="$TMP/link-called" STUB_WRITE_DURING="$TMP/work/album.tar.age" \
    run "$SCRIPT" "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ -e "$TMP/link-called" ]
  [[ "$output" == *"already exists"* ]]
  [ "$(cat "$TMP/work/album.tar.age")" = late ]
  [ "$(ls -A "$TMP/work")" = "$(printf 'album\nalbum.tar.age')" ]

  rm "$TMP/work/album.tar.age" "$TMP/link-called"
  STUB_LINK_TOUCH="$TMP/link-called" STUB_RENAME_FAIL=1 run "$SCRIPT" "$TMP/work/album"
  [ "$status" -ne 0 ]
  [ -e "$TMP/link-called" ]
  [[ "$output" == *"could not move"* ]]
  [ ! -e "$TMP/work/album.tar.age" ]
  [ "$(ls -A "$TMP/work")" = album ]
}

# Puts bsdtar in front as `tar`, the one macOS has.
use_bsdtar() {
  command -v bsdtar >/dev/null || skip "bsdtar is not installed"
  printf '#!/bin/bash\nexec bsdtar "$@"\n' >"$TMP/bin/tar"
  chmod +x "$TMP/bin/tar"
}

single_file_opens_and_matches() {
  mkdir "$TMP/out"
  run "$SCRIPT" "$TMP/work/album/a.mp4"
  [ "$status" -eq 0 ]
  run "$SCRIPT" --open "$TMP/work/album/a.mp4.tar.age" "$TMP/out"
  [ "$status" -eq 0 ]
  [[ "$output" == *"contents: all 1 entries match"* ]]
  [ "$(cat "$TMP/out/a.mp4")" = one ]
}

@test "a single file opens and matches its list" {
  single_file_opens_and_matches
}

@test "bsdtar: a single file opens and matches its list" {
  use_bsdtar
  single_file_opens_and_matches
}

# GNU tar reads \141 in a name it is given as "a".
backslash_names_are_taken_literally() {
  mkdir "$TMP/work/d\\141" "$TMP/work/da" "$TMP/out"
  echo real >"$TMP/work/d\\141/x\\141"
  echo sibling >"$TMP/work/d\\141/xa"
  echo elsewhere >"$TMP/work/da/x\\141"
  run "$SCRIPT" --remove "$TMP/work/d\\141/x\\141"
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/work/d\\141/x\\141" ]
  [ "$(cat "$TMP/work/d\\141/xa")" = sibling ]
  [ "$(cat "$TMP/work/da/x\\141")" = elsewhere ]
  mkdir "$TMP/out/o\\141" "$TMP/out/oa"
  run "$SCRIPT" --open "$TMP/work/d\\141/x\\141.tar.age" "$TMP/out/o\\141"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/out/o\\141/x\\141")" = real ]
  [ -z "$(ls -A "$TMP/out/oa")" ]
}

@test "a name with an escape in it is sealed and removed, not the file it would unescape to" {
  backslash_names_are_taken_literally
}

@test "bsdtar: a name with an escape in it is sealed and removed, not the file it would unescape to" {
  use_bsdtar
  backslash_names_are_taken_literally
}

@test "../ after a symlink names what the system opens, not the folder the link is in" {
  mkdir -p "$TMP/far/deep"
  ln -s "$TMP/far/deep" "$TMP/work/link"
  mkdir "$TMP/far/album"
  echo far >"$TMP/far/album/f.txt"
  echo far >"$TMP/far/note"
  echo near >"$TMP/work/note"
  run "$SCRIPT" --remove "$TMP/work/link/../note"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/work/note")" = near ]
  [ ! -e "$TMP/far/note" ]
  [ -f "$TMP/far/note.tar.age" ]
  run "$SCRIPT" --remove "$TMP/work/link/../album"
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/album/a.mp4" ]
  [ ! -e "$TMP/far/album" ]
  [ -f "$TMP/far/album.tar.age" ]
}

@test "a folder named - is sealed as itself, not read as the previous folder" {
  mkdir "$TMP/work/-"
  echo dash >"$TMP/work/-/d.txt"
  echo dash >"$TMP/work/-/a.mp4"
  cd "$TMP/work/album"
  cd "$TMP/work"
  run "$SCRIPT" --remove -/a.mp4
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/album/a.mp4" ]
  [ ! -e "$TMP/work/-/a.mp4" ]
  run "$SCRIPT" --remove -
  [ "$status" -eq 0 ]
  [ -f "$TMP/work/album/a.mp4" ]
  [ ! -e "$TMP/work/-" ]
  [ -f "$TMP/work/-.tar.age" ]
}
