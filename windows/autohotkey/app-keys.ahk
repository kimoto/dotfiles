#Requires AutoHotkey v2.0

; What ⌘Q, ⌘H and ⌘M do to the app in front, for mac-keys.ahk. Deciding is kept
; apart from acting, so test/app_keys_test.ahk can run the decisions.
class AppKeys {
    ; A held key repeats, and each repeat would reach the window behind the one
    ; that just went away. Longer than the longest common delay before repeating.
    static REPEAT_MS := 1000

    ; Closing these is not quitting an app: on the desktop it opens the shutdown dialog.
    static IsShell(windowClass) => windowClass ~= "^(Progman|WorkerW|Shell_TrayWnd|Shell_SecondaryTrayWnd)$"

    ; Q sits next to W and Tab, and a slip in a game may lose more than a dialog saves.
    ; The name covers a game in a window, where nothing else tells it from an app.
    static IsGame(path, borderless) => borderless || path ~= "i)\\(steamapps\\common\\|ffxiv(_dx11)?\.exe$)"

    static MayClose(windowClass, path, borderless) {
        return windowClass != "" && !this.IsShell(windowClass) && !this.IsGame(path, borderless)
    }

    ; Every press moves the clock on, so a key held for long stays one press.
    static IsNewPress(key, now) {
        static last := Map()
        fresh := !last.Has(key) || now - last[key] >= this.REPEAT_MS
        last[key] := now
        return fresh
    }

    static Run(key) {
        if !this.IsNewPress(key, A_TickCount)
            return
        try {
            hwnd := WinExist("A")
            if !hwnd
                return
            target := "ahk_id " hwnd
            windowClass := WinGetClass(target)
            if this.IsShell(windowClass)
                return
            switch key {
                case "q":
                    if this.MayClose(windowClass, WinGetProcessPath(target), this.Borderless(hwnd))
                        WinClose(target)
                case "h":
                    for other in WinGetList("ahk_class " windowClass " ahk_exe " WinGetProcessName(target))
                        WinMinimize("ahk_id " other)
                case "m":
                    WinMinimize(target)
            }
        } catch TargetError {
            ; The window went away by itself between the key and the action.
            return
        } catch OSError as err {
            ; An elevated app refuses to be looked at or changed.
            TrayTip("The window did not respond: " err.Message, "⌘ shortcuts")
        }
    }

    ; No title bar and the whole monitor: how games draw their full screen.
    static Borderless(hwnd) {
        static WS_CAPTION := 0xC00000
        target := "ahk_id " hwnd
        if (WinGetStyle(target) & WS_CAPTION) = WS_CAPTION
            return false
        WinGetPos(&x, &y, &w, &h, target)
        MonitorGet(RectangleMonitor(hwnd), &left, &top, &right, &bottom)
        return x <= left && y <= top && x + w >= right && y + h >= bottom
    }
}
