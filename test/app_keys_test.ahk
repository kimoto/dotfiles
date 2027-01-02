#Requires AutoHotkey v2.0
; What ⌘Q may close (windows/autohotkey/app-keys.ahk), and that a held key is one press.
; Run: AutoHotkey64.exe /ErrorStdOut test\app_keys_test.ahk; exits 1 on a failure.
#Include %A_ScriptDir%\..\windows\autohotkey\app-keys.ahk
; A runtime error would otherwise wait on a dialog nobody closes.
OnError((err, *) => (FileAppend("ERROR " err.Message " at line " err.Line "`n", "*", "UTF-8"), ExitApp(2)))
fails := 0
Eq(name, got, want) {
    global fails
    if (got !== want) {
        fails += 1
        FileAppend("FAIL " name ": got " got ", want " want "`n", "*", "UTF-8")
    }
}
; AppKeys.Borderless calls the one in mac-keys.ahk; nothing here reaches it.
RectangleMonitor(hwnd) => 1

Closes(windowClass, path, borderless := false) => !!AppKeys.MayClose(windowClass, path, borderless)
Eq("an app closes", Closes("Notepad", "C:\Windows\System32\notepad.exe"), true)
Eq("a folder window closes", Closes("CabinetWClass", "C:\Windows\explorer.exe"), true)
Eq("the desktop does not", Closes("Progman", "C:\Windows\explorer.exe"), false)
Eq("the desktop behind a wallpaper does not", Closes("WorkerW", "C:\Windows\explorer.exe"), false)
Eq("the taskbar does not", Closes("Shell_TrayWnd", "C:\Windows\explorer.exe"), false)
Eq("no window does not", Closes("", ""), false)
Eq("a game in a window does not", Closes("FFXIVGAME", "D:\Games\game\ffxiv_dx11.exe"), false)
Eq("a Steam game does not", Closes("UnityWndClass", "D:\SteamLibrary\steamapps\common\Some Game\some.exe"), false)
Eq("Steam itself closes", Closes("SDL_app", "C:\Program Files (x86)\Steam\steam.exe"), true)
Eq("full screen without a title bar does not", Closes("Other", "D:\other.exe", true), false)

Eq("first press", AppKeys.IsNewPress("q", 5000), true)
Eq("the first repeat after the delay", AppKeys.IsNewPress("q", 5500), false)
Eq("a repeat long after the press", AppKeys.IsNewPress("q", 6400), false)
Eq("another key is its own press", AppKeys.IsNewPress("m", 6400), true)
Eq("pressed again after letting go", AppKeys.IsNewPress("q", 6400 + AppKeys.REPEAT_MS), true)

if fails {
    FileAppend(fails " failed`n", "*", "UTF-8")
    ExitApp(1)
}
FileAppend("ok`n", "*", "UTF-8")
ExitApp(0)
