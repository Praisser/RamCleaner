; =====================================================================
;  RAM Cleaner - 32-bit x86 assembly (MASM), plain Win32 API, no runtime
;
;  Clean RAM   : asks Windows to take back idle memory from running
;                programs. The program used last is left alone, and so
;                are small or busy ones: they would load it straight back.
;  Deep clean  : also writes out modified pages and empties the file
;                caches (needs administrator rights).
;  App list    : real private memory per app, with a polite "close" button.
;
;  Nothing is deleted, no service is changed and no process is killed.
;
;  Command line: RamCleaner.exe /clean   or   RamCleaner.exe /deep
;                runs without a window. Exit code 0 = every step worked.
; =====================================================================
.686
.model flat, stdcall
option casemap:none

; ---------------------------------------------------------------- types
WNDCLASSEXW STRUCT
    cbSize          dd ?
    wstyle          dd ?
    lpfnWndProc     dd ?
    cbClsExtra      dd ?
    cbWndExtra      dd ?
    hInstance       dd ?
    hIcon           dd ?
    hCursor         dd ?
    hbrBackground   dd ?
    lpszMenuName    dd ?
    lpszClassName   dd ?
    hIconSm         dd ?
WNDCLASSEXW ENDS

NOTIFYDATA STRUCT                   ; NOTIFYICONDATAW, Windows 2000 layout
    cbSize          dd ?
    hWnd            dd ?
    uID             dd ?
    uFlags          dd ?
    uCallback       dd ?
    hIcon           dd ?
    szTip           dw 128 dup(?)
    dwState         dd ?
    dwStateMask     dd ?
    szInfo          dw 256 dup(?)
    uTimeout        dd ?
    szInfoTitle     dw 64 dup(?)
    dwInfoFlags     dd ?
NOTIFYDATA ENDS

WINMSG STRUCT
    hwnd            dd ?
    message         dd ?
    wParam          dd ?
    lParam          dd ?
    time            dd ?
    ptx             dd ?
    pty             dd ?
WINMSG ENDS

WINRECT STRUCT
    left            dd ?
    top             dd ?
    right           dd ?
    bottom          dd ?
WINRECT ENDS

LVITEMW STRUCT
    imask           dd ?
    iItem           dd ?
    iSubItem        dd ?
    state           dd ?
    stateMask       dd ?
    pszText         dd ?
    cchTextMax      dd ?
    iImage          dd ?
    lParam          dd ?
    iIndent         dd ?
    iGroupId        dd ?
    cColumns        dd ?
    puColumns       dd ?
    piColFmt        dd ?
    iGroup          dd ?
LVITEMW ENDS

LVCOLUMNW STRUCT
    imask           dd ?
    fmt             dd ?
    colwidth        dd ?
    pszText         dd ?
    cchTextMax      dd ?
    iSubItem        dd ?
    iImage          dd ?
    iOrder          dd ?
LVCOLUMNW ENDS

NAMELEN     EQU 64
MAXGROUPS   EQU 512
MAXROWS     EQU 100
MAXNEVER    EQU 64                  ; apps on the never-clean list
PATHLEN     EQU 520

APPGROUP STRUCT                     ; all processes that share one name
    gname           dw NAMELEN dup(?)
    kb              dd ?
    procs           dd ?
    hash            dd ?            ; quick check before comparing names
APPGROUP ENDS

SHOWNROW STRUCT                     ; what a list row displays right now
    sname           dw NAMELEN dup(?)
    skey            dd ?
    sprocs          dd ?
    snever          dd ?
SHOWNROW ENDS

SNAPBUF STRUCT                      ; reusable buffer for the process list
    pData           dd ?
    bytes           dd ?
SNAPBUF ENDS

; SYSTEM_PROCESS_INFORMATION, 32-bit layout (byte offsets)
SPI_NEXT        EQU 0
SPI_PRIVWS_LO   EQU 8               ; private working set (zero on XP)
SPI_PRIVWS_HI   EQU 12
SPI_CYCLES_LO   EQU 24              ; processor cycles used (zero on XP)
SPI_CYCLES_HI   EQU 28
SPI_NAMELEN     EQU 56
SPI_NAMEPTR     EQU 60
SPI_PID         EQU 68
SPI_WS          EQU 104

; ------------------------------------------------------------ constants
WS_CHILD_VIS    EQU 50000000h
WS_TAB          EQU 00010000h
WM_DONE         EQU 8001h           ; WM_APP + 1
LVM_FIRST       EQU 1000h
LVM_COUNT       EQU LVM_FIRST + 4
LVM_DELETEITEM  EQU LVM_FIRST + 8
LVM_NEXTITEM    EQU LVM_FIRST + 12
LVM_SETSTATE    EQU LVM_FIRST + 43
LVM_SETEXSTYLE  EQU LVM_FIRST + 54
LVM_INSERTITEMW EQU LVM_FIRST + 77
LVM_INSERTCOLW  EQU LVM_FIRST + 97
LVM_GETTEXTW    EQU LVM_FIRST + 115
LVM_SETTEXTW    EQU LVM_FIRST + 116

ID_CLEAN        EQU 1               ; same as IDOK, so Enter works
ID_DEEP         EQU 101
ID_STARTUP      EQU 102
ID_CLOSEAPP     EQU 103
ID_LIST         EQU 104
ID_AUTO         EQU 105
ID_START        EQU 106
ID_NEVER        EQU 107
ID_OPEN         EQU 201             ; tray menu
ID_TRAYDEEP     EQU 202
ID_TRAYAUTO     EQU 203
ID_EXIT         EQU 204
WM_TRAY         EQU 8002h           ; from the tray icon
WM_SHOWME       EQU 8003h           ; from a second copy being started

SMALL_BYTES     EQU 15 * 1048576    ; not worth trimming below this
SAMPLE_MS       EQU 100             ; how long activity is watched
BUSY_SHARE      EQU 8               ; busy = over 1/8 of one core

AUTO_DEFAULT    EQU 85              ; percent of RAM in use
AUTO_PAUSE      EQU 300             ; seconds between automatic cleans

FAIL_CACHE      EQU 1               ; bits of gFail / the exit code
FAIL_MODIFIED   EQU 2
FAIL_STANDBY    EQU 4
FAIL_SNAPSHOT   EQU 8

; ----------------------------------------------------------- prototypes
GetModuleHandleW            PROTO :DWORD
GetModuleFileNameW          PROTO :DWORD,:DWORD,:DWORD
GetProcAddress              PROTO :DWORD,:DWORD
GetCommandLineW             PROTO
GetCurrentProcess           PROTO
GetCurrentProcessId         PROTO
GetLastError                PROTO
ExitProcess                 PROTO :DWORD
CreateThread                PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
OpenProcess                 PROTO :DWORD,:DWORD,:DWORD
CloseHandle                 PROTO :DWORD
VirtualAlloc                PROTO :DWORD,:DWORD,:DWORD,:DWORD
VirtualFree                 PROTO :DWORD,:DWORD,:DWORD
GlobalMemoryStatusEx        PROTO :DWORD
Sleep                       PROTO :DWORD
MulDiv                      PROTO :DWORD,:DWORD,:DWORD
lstrcmpiW                   PROTO :DWORD,:DWORD
lstrcpynW                   PROTO :DWORD,:DWORD,:DWORD
ExpandEnvironmentStringsW   PROTO :DWORD,:DWORD,:DWORD
NtQuerySystemInformation    PROTO :DWORD,:DWORD,:DWORD,:DWORD
NtSetSystemInformation      PROTO :DWORD,:DWORD,:DWORD
EmptyWorkingSet             PROTO :DWORD
OpenProcessToken            PROTO :DWORD,:DWORD,:DWORD
LookupPrivilegeValueW       PROTO :DWORD,:DWORD,:DWORD
AdjustTokenPrivileges       PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
RegOpenKeyExW               PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
RegCreateKeyExW             PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
RegQueryValueExW            PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
RegSetValueExW              PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
RegCloseKey                 PROTO :DWORD
RegDeleteValueW             PROTO :DWORD,:DWORD
RegEnumValueW               PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
lstrlenW                    PROTO :DWORD
Shell_NotifyIconW           PROTO :DWORD,:DWORD
RegisterWindowMessageW      PROTO :DWORD
LoadImageW                  PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
CreatePopupMenu             PROTO
AppendMenuW                 PROTO :DWORD,:DWORD,:DWORD,:DWORD
SetMenuDefaultItem          PROTO :DWORD,:DWORD,:DWORD
TrackPopupMenu              PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
DestroyMenu                 PROTO :DWORD
GetCursorPos                PROTO :DWORD
SetForegroundWindow         PROTO :DWORD
AllowSetForegroundWindow    PROTO :DWORD
FindWindowW                 PROTO :DWORD,:DWORD
GetShellWindow              PROTO
CreateSolidBrush            PROTO :DWORD
DeleteObject                PROTO :DWORD
FillRect                    PROTO :DWORD,:DWORD,:DWORD
FrameRect                   PROTO :DWORD,:DWORD,:DWORD
InvalidateRect              PROTO :DWORD,:DWORD,:DWORD
CommandLineToArgvW          PROTO :DWORD,:DWORD
ShellExecuteW               PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
InitCommonControlsEx        PROTO :DWORD
CreateFontW                 PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
GetDeviceCaps               PROTO :DWORD,:DWORD
SetBkMode                   PROTO :DWORD,:DWORD
GetDC                       PROTO :DWORD
ReleaseDC                   PROTO :DWORD,:DWORD
RegisterClassExW            PROTO :DWORD
CreateWindowExW             PROTO :DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD,:DWORD
AdjustWindowRectEx          PROTO :DWORD,:DWORD,:DWORD,:DWORD
DestroyWindow               PROTO :DWORD
ShowWindow                  PROTO :DWORD,:DWORD
UpdateWindow                PROTO :DWORD
EnableWindow                PROTO :DWORD,:DWORD
SetFocus                    PROTO :DWORD
SetWindowTextW              PROTO :DWORD,:DWORD
SetTimer                    PROTO :DWORD,:DWORD,:DWORD,:DWORD
KillTimer                   PROTO :DWORD,:DWORD
GetMessageW                 PROTO :DWORD,:DWORD,:DWORD,:DWORD
IsDialogMessageW            PROTO :DWORD,:DWORD
TranslateMessage            PROTO :DWORD
DispatchMessageW            PROTO :DWORD
PostQuitMessage             PROTO :DWORD
PostMessageW                PROTO :DWORD,:DWORD,:DWORD,:DWORD
SendMessageW                PROTO :DWORD,:DWORD,:DWORD,:DWORD
DefWindowProcW              PROTO :DWORD,:DWORD,:DWORD,:DWORD
MessageBoxW                 PROTO :DWORD,:DWORD,:DWORD,:DWORD
LoadIconW                   PROTO :DWORD,:DWORD
LoadCursorW                 PROTO :DWORD,:DWORD
GetSysColorBrush            PROTO :DWORD
GetSystemMetrics            PROTO :DWORD
GetForegroundWindow         PROTO
GetWindowThreadProcessId    PROTO :DWORD,:DWORD
EnumWindows                 PROTO :DWORD,:DWORD
IsWindowVisible             PROTO :DWORD
IsIconic                    PROTO :DWORD
GetWindow                   PROTO :DWORD,:DWORD
GetWindowLongW              PROTO :DWORD,:DWORD
wsprintfW                   PROTO C :VARARG

WndProc                     PROTO :DWORD,:DWORD,:DWORD,:DWORD
CloseEnumProc               PROTO :DWORD,:DWORD
CleanCore                   PROTO :DWORD
CleanThread                 PROTO :DWORD

; ------------------------------------------------- wide string helpers
WCHARS MACRO text:REQ               ; characters only, no terminator; ^ means %
    FORC ch, <text>
        IFIDN <&ch>, <^>
            dw 25h
        ELSE
            dw '&ch'
        ENDIF
    ENDM
ENDM
WSTR MACRO lbl:REQ, text:REQ        ; zero-terminated UTF-16 string
    lbl LABEL WORD
    WCHARS <text>
    dw 0
ENDM

.const
WSTR sClass,        <RamCleanerMain>
WSTR sTitle,        <RAM Cleaner>
WSTR sTitleAdmin,   <RAM Cleaner (administrator)>
WSTR sStatic,       <STATIC>
WSTR sButton,       <BUTTON>
WSTR sListView,     <SysListView32>
WSTR sFont,         <Segoe UI>
WSTR sBtnClean,     <Clean RAM>
WSTR sBtnDeep,      <Deep clean>
WSTR sBtnStartup,   <Startup apps...>
WSTR sBtnClose,     <Close selected app>
WSTR sColApp,       <App>
WSTR sColProcs,     <Processes>
WSTR sColMem,       <Memory>
WSTR sHint,         <Closing unused apps frees RAM for longest.>
WSTR sReady,        <Clean RAM takes back idle memory. Deep clean also empties the Windows file cache, so things may load a little slower right after it.>
WSTR sFmtAuto,      <Clean automatically when RAM is ^u^^ full>
WSTR sFmtAutoDone,  <Automatic clean. ^s>
WSTR sRegKey,       <Software\RamCleaner>
WSTR sRegValue,     <AutoCleanPercent>
WSTR sRegHint,      <TrayHintShown>
WSTR sNeverKey,     <Software\RamCleaner\NeverClean>
WSTR sRunKey,       <Software\Microsoft\Windows\CurrentVersion\Run>
WSTR sApprovedKey,  <Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run>
WSTR sRunName,      <RamCleaner>
sFmtRun LABEL WORD                  ; "path" /tray
dw 22h
WCHARS <^s>
dw 22h
WCHARS < /tray>
dw 0
WSTR sArgTray,      </tray>
WSTR sBtnStart,     <Start with Windows>
WSTR sBtnNever,     <Never clean this app>
WSTR sBtnAllow,     <Allow cleaning again>
WSTR sColClean,     <Cleaning>
WSTR sNever,        <never>
sEmpty              dw 0
WSTR sStartOn,      <RAM Cleaner will start hidden by the clock when you sign in to Windows.>
WSTR sStartOff,     <RAM Cleaner will not start with Windows.>
WSTR sFmtNever,     <^s will never be cleaned, not even by automatic or deep clean.>
WSTR sFmtAllow,     <^s can be cleaned again.>
WSTR sNotSaved,     <Windows could not save that choice, so nothing was changed.>
WSTR sTaskbarMsg,   <TaskbarCreated>
WSTR sUser32,       <user32.dll>
WSTR sFmtTip,       <RAM Cleaner: ^u^^ used, ^s available>
WSTR sTrayHint,     <Still running here. Click the icon to open it, or right-click for the menu.>
WSTR sMenuOpen,     <Open RAM Cleaner>
WSTR sMenuExit,     <Exit>
WSTR sWorking,      <Cleaning...>
WSTR sFmtUsage,     <^s used of ^s (^u^^).  ^s available.>
WSTR sFmtGB,        <^u.^u GB>
WSTR sFmtMB,        <^u MB>
WSTR sFmtNum,       <^u>
WSTR sFmtFreed,     <Done. Freed ^s. Available RAM went from ^s to ^s. Trimmed ^u processes and left small or busy ones alone.>
WSTR sFmtNothing,   <Done, but there was nothing worth freeing. ^s is available.>
WSTR sFmtPartial,   <Trimmed ^u processes and ^s is available, but Windows refused some deep clean steps (code ^u).>
WSTR sSnapFail,     <Windows did not return the process list, so nothing was cleaned.>
WSTR sFmtClosing,   <Asked ^s to close. Check its window in case it wants you to save.>
WSTR sFmtNoWindow,  <^s has no window to close. If you do not need it, turn it off in Startup apps.>
WSTR sFmtSystem,    <^s is part of Windows, so it is left alone.>
WSTR sPickApp,      <Select an app in the list first.>
sFmtConfirm LABEL WORD
WCHARS <Close ^s?>
dw 13,10,13,10
WCHARS <All of its windows will be asked to close. Save your work first.>
dw 0
sAskAdmin LABEL WORD
WCHARS <Deep clean needs administrator rights.>
dw 13,10,13,10
WCHARS <Restart RAM Cleaner as administrator and deep clean now?>
dw 0
WSTR sRunAs,        <runas>
WSTR sOpen,         <open>
WSTR sUriStartup,   <ms-settings:startupapps>
WSTR sMsconfig,     <msconfig.exe>
sMsconfig64 LABEL WORD
WCHARS <^windir^\Sysnative\msconfig.exe>
dw 0
WSTR sArgClean,     </clean>
WSTR sArgDeep,      </deep>
WSTR sArgDeepWin,   </deepwindow>
WSTR sPrivProfile,  <SeProfileSingleProcessPrivilege>
WSTR sPrivQuota,    <SeIncreaseQuotaPrivilege>
WSTR sPrivDebug,    <SeDebugPrivilege>
WSTR sExplorer,     <explorer.exe>
WSTR sFrameHost,    <ApplicationFrameHost.exe>
WSTR sCompress,     <Memory Compression>
WSTR sRegistry,     <Registry>
WSTR sKernel32,     <kernel32.dll>
aSetCache           db "SetSystemFileCacheSize",0
aMsgFilter          db "ChangeWindowMessageFilter",0

.data?
hInst       dd ?
hMain       dd ?
hUsage      dd ?
hBar        dd ?
hStatus     dd ?
hList       dd ?
hBtnClean   dd ?
hBtnDeep    dd ?
hBtnClose   dd ?
hFontText   dd ?
hFontBig    dd ?
gDpi        dd ?
gOwnPid     dd ?
gFgPid      dd ?                    ; program the user worked with last
gIsAdmin    dd ?
gBusy       dd ?
gTick       dd ?
gBefore     dd ?                    ; available RAM in KB
gAfter      dd ?
gTrimmed    dd ?
gFail       dd ?
gCount      dd ?
gCloseSnap  dd ?
gCloseCnt   dd ?
hAuto       dd ?
gPercent    dd ?                    ; RAM in use
gAutoPct    dd ?                    ; 0 = automatic cleaning is off
gAutoSet    dd ?                    ; level used when it is on
gAutoWait   dd ?
gWasAuto    dd ?
gUiSnap     SNAPBUF <>              ; window thread
gWorkSnap   SNAPBUF <>              ; cleaning thread
gOldSnap    SNAPBUF <>              ; cleaning thread, earlier sample
gStartDeep  dd ?
gTrayOk     dd ?                    ; the icon is really there
gTipPct     dd ?
gTaskbarMsg dd ?
gHintShown  dd ?
gStartTray  dd ?                    ; started with /tray
hStart      dd ?
hBtnNever   dd ?
gNeverText  dd ?
gNeverCount dd ?
gNever      dw MAXNEVER * NAMELEN dup(?)
gTray       NOTIFYDATA <>
gShown      SHOWNROW MAXROWS dup(<>)
gOrder      dd MAXGROUPS dup(?)
gGroups     APPGROUP MAXGROUPS dup(<>)
gSelName    dw NAMELEN dup(?)
gCloseName  dw NAMELEN dup(?)
gUsageText  dw 128 dup(?)

.code
; ===================================================== small utilities

; StrEqW: eax = 1 if both strings are identical, else 0
StrEqW PROC USES esi edi pA:DWORD, pB:DWORD
    mov     esi, pA
    mov     edi, pB
@@: mov     ax, [esi]
    cmp     ax, [edi]
    jne     differs
    test    ax, ax
    jz      same
    add     esi, 2
    add     edi, 2
    jmp     @B
same:
    mov     eax, 1
    ret
differs:
    xor     eax, eax
    ret
StrEqW ENDP

; FormatKB: writes "7.3 GB" or "512 MB"
FormatKB PROC kbytes:DWORD, pBuf:DWORD
    mov     eax, kbytes
    cmp     eax, 1048576
    jb      asMB
    mov     ecx, 10
    mul     ecx
    shrd    eax, edx, 20            ; tenths of a GB
    xor     edx, edx
    div     ecx
    invoke  wsprintfW, pBuf, OFFSET sFmtGB, eax, edx
    ret
asMB:
    shr     eax, 10
    invoke  wsprintfW, pBuf, OFFSET sFmtMB, eax
    ret
FormatKB ENDP

; ReadMemory: eax = available KB, edx = total KB, ecx = percent in use
ReadMemory PROC USES ebx
    LOCAL   ms[16]:DWORD            ; MEMORYSTATUSEX, 64 bytes
    mov     ms[0], 64
    invoke  GlobalMemoryStatusEx, ADDR ms
    mov     eax, ms[8]
    mov     edx, ms[12]
    shrd    eax, edx, 10
    mov     ebx, eax
    mov     eax, ms[16]
    mov     edx, ms[20]
    shrd    eax, edx, 10
    mov     edx, ebx
    mov     ecx, ms[4]
    ret
ReadMemory ENDP

; EnablePriv: eax = 1 if this process now holds the privilege
EnablePriv PROC USES ebx pName:DWORD
    LOCAL   hTok:DWORD
    LOCAL   tp[4]:DWORD             ; TOKEN_PRIVILEGES with one entry
    invoke  GetCurrentProcess
    mov     ecx, eax
    invoke  OpenProcessToken, ecx, 28h, ADDR hTok
    test    eax, eax
    jz      done
    xor     ebx, ebx
    mov     tp[0], 1
    mov     tp[12], 2               ; SE_PRIVILEGE_ENABLED
    invoke  LookupPrivilegeValueW, 0, pName, ADDR tp[4]
    test    eax, eax
    jz      closeTok
    invoke  AdjustTokenPrivileges, hTok, 0, ADDR tp, 0, 0, 0
    test    eax, eax
    jz      closeTok
    invoke  GetLastError            ; 1300 = the account does not have it
    test    eax, eax
    jnz     closeTok
    inc     ebx
closeTok:
    invoke  CloseHandle, hTok
    mov     eax, ebx
done:
    ret
EnablePriv ENDP

; ==================================================== process snapshot

; Snapshot: eax = process list or 0. The buffer is kept and reused.
Snapshot PROC USES esi pCache:DWORD
    LOCAL   needed:DWORD
    mov     esi, pCache
again:
    cmp     [esi].SNAPBUF.pData, 0
    jne     query
    cmp     [esi].SNAPBUF.bytes, 0
    jne     @F
    mov     [esi].SNAPBUF.bytes, 80000h
@@: invoke  VirtualAlloc, 0, [esi].SNAPBUF.bytes, 3000h, 4
    test    eax, eax
    jz      done
    mov     [esi].SNAPBUF.pData, eax
query:
    invoke  NtQuerySystemInformation, 5, [esi].SNAPBUF.pData, [esi].SNAPBUF.bytes, ADDR needed
    test    eax, eax
    jns     good
    cmp     eax, 0C0000004h         ; buffer too small
    jne     failed
    invoke  VirtualFree, [esi].SNAPBUF.pData, 0, 8000h
    mov     [esi].SNAPBUF.pData, 0
    shl     [esi].SNAPBUF.bytes, 1
    cmp     [esi].SNAPBUF.bytes, 4000000h
    jbe     again
    mov     [esi].SNAPBUF.bytes, 0
failed:
    xor     eax, eax
    ret
good:
    mov     eax, [esi].SNAPBUF.pData
done:
    ret
Snapshot ENDP

; HashName: eax = hash of a zero-terminated name
HashName PROC USES esi pName:DWORD
    mov     esi, pName
    xor     eax, eax
@@: movzx   ecx, WORD PTR [esi]
    test    ecx, ecx
    jz      done
    imul    eax, eax, 31
    add     eax, ecx
    add     esi, 2
    jmp     @B
done:
    ret
HashName ENDP

; CopyName: copies the image name of a snapshot entry, always terminated
CopyName PROC USES esi edi pEntry:DWORD, pDst:DWORD
    mov     esi, pEntry
    mov     edi, pDst
    movzx   ecx, WORD PTR [esi+SPI_NAMELEN]
    shr     ecx, 1
    cmp     ecx, NAMELEN-1
    jbe     @F
    mov     ecx, NAMELEN-1
@@: mov     esi, [esi+SPI_NAMEPTR]
    test    esi, esi
    jnz     @F
    xor     ecx, ecx
@@: cld
    rep     movsw
    mov     WORD PTR [edi], 0
    ret
CopyName ENDP

; NameOfPid: eax = 1 and the name in pDst if the pid is in the snapshot
NameOfPid PROC USES esi pSnap:DWORD, pid:DWORD, pDst:DWORD
    mov     esi, pSnap
next:
    mov     eax, pid
    cmp     [esi+SPI_PID], eax
    je      found
    mov     eax, [esi+SPI_NEXT]
    test    eax, eax
    jz      done                    ; eax = 0
    add     esi, eax
    jmp     next
found:
    invoke  CopyName, esi, pDst
    mov     eax, 1
done:
    ret
NameOfPid ENDP

; BuildGroups: adds up memory per app name, largest first. eax = 0 on failure
BuildGroups PROC USES ebx esi edi
    LOCAL   kbytes:DWORD
    LOCAL   nmHash:DWORD
    LOCAL   nm[NAMELEN]:WORD
    invoke  Snapshot, OFFSET gUiSnap
    test    eax, eax
    jz      done
    mov     esi, eax
    mov     gCount, 0
nextProc:
    cmp     DWORD PTR [esi+SPI_PID], 0      ; idle process
    je      advance
    invoke  CopyName, esi, ADDR nm
    cmp     nm[0], 0
    je      advance
    mov     eax, [esi+SPI_PRIVWS_LO]
    mov     edx, [esi+SPI_PRIVWS_HI]
    mov     ecx, eax
    or      ecx, edx
    jnz     haveSize
    mov     eax, [esi+SPI_WS]               ; XP has no private figure
haveSize:
    shrd    eax, edx, 10
    mov     kbytes, eax
    invoke  HashName, ADDR nm
    mov     nmHash, eax
    xor     ebx, ebx
    mov     edi, OFFSET gGroups
findGroup:
    cmp     ebx, gCount
    jae     newGroup
    mov     eax, nmHash
    cmp     [edi].APPGROUP.hash, eax
    jne     @F
    invoke  StrEqW, edi, ADDR nm
    test    eax, eax
    jnz     addTo
@@: inc     ebx
    add     edi, SIZEOF APPGROUP
    jmp     findGroup
newGroup:
    cmp     ebx, MAXGROUPS
    jae     advance
    invoke  lstrcpynW, edi, ADDR nm, NAMELEN
    mov     [edi].APPGROUP.kb, 0
    mov     [edi].APPGROUP.procs, 0
    mov     eax, nmHash
    mov     [edi].APPGROUP.hash, eax
    inc     gCount
addTo:
    mov     eax, kbytes
    add     [edi].APPGROUP.kb, eax
    inc     [edi].APPGROUP.procs
advance:
    mov     eax, [esi+SPI_NEXT]
    test    eax, eax
    jz      sortStart
    add     esi, eax
    jmp     nextProc

sortStart:                                  ; insertion sort of pointers
    xor     ebx, ebx
    mov     edi, OFFSET gGroups
sortNext:
    cmp     ebx, gCount
    jae     sorted
    mov     eax, [edi].APPGROUP.kb
    mov     ecx, ebx
shift:
    test    ecx, ecx
    jz      place
    mov     edx, gOrder[ecx*4-4]
    cmp     [edx].APPGROUP.kb, eax
    jae     place
    mov     gOrder[ecx*4], edx
    dec     ecx
    jmp     shift
place:
    mov     gOrder[ecx*4], edi
    inc     ebx
    add     edi, SIZEOF APPGROUP
    jmp     sortNext
sorted:
    mov     eax, 1
done:
    ret
BuildGroups ENDP

; ================================================== never-clean list
; Stored as value names under HKCU\Software\RamCleaner\NeverClean

LoadNever PROC USES ebx edi
    LOCAL   hKey:DWORD
    LOCAL   cch:DWORD
    LOCAL   nm[256]:WORD
    mov     gNeverCount, 0
    invoke  RegOpenKeyExW, 80000001h, OFFSET sNeverKey, 0, 20019h, ADDR hKey
    test    eax, eax
    jnz     done
    xor     ebx, ebx
    mov     edi, OFFSET gNever
next:
    cmp     gNeverCount, MAXNEVER
    jae     close
    mov     cch, 256
    invoke  RegEnumValueW, hKey, ebx, ADDR nm, ADDR cch, 0, 0, 0, 0
    inc     ebx
    cmp     eax, 234                        ; name too long to be a program
    je      next
    test    eax, eax
    jnz     close
    cmp     nm[0], 0
    je      next
    invoke  lstrcpynW, edi, ADDR nm, NAMELEN
    add     edi, NAMELEN * 2
    inc     gNeverCount
    jmp     next
close:
    invoke  RegCloseKey, hKey
done:
    ret
LoadNever ENDP

; IsNever: eax = 1 if the app is on the list
IsNever PROC USES ebx edi pName:DWORD
    xor     ebx, ebx
    mov     edi, OFFSET gNever
next:
    cmp     ebx, gNeverCount
    jae     no
    invoke  lstrcmpiW, edi, pName
    test    eax, eax
    jz      yes
    inc     ebx
    add     edi, NAMELEN * 2
    jmp     next
yes:
    mov     eax, 1
    ret
no:
    xor     eax, eax
    ret
IsNever ENDP

; SetNever: adds (on = 1) or removes an app. eax = 1 if it was stored
SetNever PROC USES ebx pName:DWORD, on:DWORD
    LOCAL   hKey:DWORD
    xor     ebx, ebx
    cmp     on, 0
    je      @F
    cmp     gNeverCount, MAXNEVER
    jae     done
@@: invoke  RegCreateKeyExW, 80000001h, OFFSET sNeverKey, 0, 0, 0, 2, 0, ADDR hKey, 0
    test    eax, eax
    jnz     done
    cmp     on, 0
    je      remove
    invoke  RegSetValueExW, hKey, pName, 0, 4, ADDR on, 4
    jmp     check
remove:
    invoke  RegDeleteValueW, hKey, pName
check:
    test    eax, eax
    jnz     @F
    inc     ebx
@@: invoke  RegCloseKey, hKey
    invoke  LoadNever
done:
    mov     eax, ebx
    ret
SetNever ENDP

; =========================================================== cleaning

; MemoryCommand: eax = 0 on success (SystemMemoryListInformation, Vista+)
MemoryCommand PROC cmd:DWORD
    invoke  NtSetSystemInformation, 80, ADDR cmd, 4
    ret
MemoryCommand ENDP

; WorthTrimming: eax = 1 if a process holds enough memory and is not busy.
; elapsed = processor clock ticks between both snapshots, divided by 1024
WorthTrimming PROC USES esi edi pOld:DWORD, pEntry:DWORD, elapsed:DWORD
    mov     edi, pEntry
    cmp     DWORD PTR [edi+SPI_WS], SMALL_BYTES
    jae     bigEnough
    cmp     DWORD PTR [edi+SPI_PRIVWS_HI], 0
    jne     bigEnough
    cmp     DWORD PTR [edi+SPI_PRIVWS_LO], SMALL_BYTES
    jb      no
bigEnough:
    mov     esi, pOld
    mov     ecx, [edi+SPI_PID]
find:
    cmp     [esi+SPI_PID], ecx
    je      found
    mov     eax, [esi+SPI_NEXT]
    test    eax, eax
    jz      no                              ; only just started: leave it
    add     esi, eax
    jmp     find
found:
    mov     eax, [edi+SPI_CYCLES_LO]
    mov     edx, [edi+SPI_CYCLES_HI]
    sub     eax, [esi+SPI_CYCLES_LO]
    sbb     edx, [esi+SPI_CYCLES_HI]
    shrd    eax, edx, 10
    mov     ecx, BUSY_SHARE
    mul     ecx
    test    edx, edx
    jnz     no
    cmp     eax, elapsed
    ja      no
    mov     eax, 1
    ret
no:
    xor     eax, eax
    ret
WorthTrimming ENDP

; CleanCore: deep = 0 or 1. Results go to gBefore/gAfter/gTrimmed/gFail
CleanCore PROC USES ebx esi edi deep:DWORD
    LOCAL   pSnap:DWORD
    LOCAL   nm[NAMELEN]:WORD
    LOCAL   keep[NAMELEN]:WORD
    LOCAL   pOld:DWORD
    LOCAL   elapsed:DWORD
    mov     gTrimmed, 0
    mov     gFail, 0
    invoke  ReadMemory
    mov     gBefore, eax
    mov     gAfter, eax
    invoke  Snapshot, OFFSET gOldSnap       ; two samples show who is busy
    mov     pOld, eax
    test    eax, eax
    jz      noList
    rdtsc
    mov     ebx, eax
    mov     edi, edx
    invoke  Sleep, SAMPLE_MS
    rdtsc
    sub     eax, ebx
    sbb     edx, edi
    shrd    eax, edx, 10
    mov     elapsed, eax
    invoke  Snapshot, OFFSET gWorkSnap
    test    eax, eax
    jnz     @F
noList:
    mov     gFail, FAIL_SNAPSHOT
    ret
@@: mov     pSnap, eax
    mov     esi, eax
    mov     keep[0], 0
    cmp     gFgPid, 0
    je      nextProc
    invoke  NameOfPid, pSnap, gFgPid, ADDR keep
nextProc:
    mov     edi, [esi+SPI_PID]
    cmp     edi, 4                          ; idle and System
    jbe     advance
    cmp     edi, gOwnPid
    je      advance
    invoke  WorthTrimming, pOld, esi, elapsed
    test    eax, eax
    jz      advance
    invoke  CopyName, esi, ADDR nm
    invoke  StrEqW, ADDR nm, ADDR keep
    test    eax, eax
    jnz     advance
    invoke  IsNever, ADDR nm                ; the user protected it
    test    eax, eax
    jnz     advance
    invoke  StrEqW, ADDR nm, OFFSET sCompress ; would only push it to disk
    test    eax, eax
    jnz     advance
    invoke  StrEqW, ADDR nm, OFFSET sRegistry
    test    eax, eax
    jnz     advance
    invoke  StrEqW, ADDR nm, OFFSET sExplorer ; desktop and taskbar: always in use
    test    eax, eax
    jnz     advance
    invoke  OpenProcess, 500h, 0, edi       ; QUERY_INFORMATION + SET_QUOTA
    test    eax, eax
    jz      advance                         ; protected by Windows: skip
    mov     ebx, eax
    invoke  EmptyWorkingSet, ebx
    test    eax, eax
    jz      @F
    inc     gTrimmed
@@: invoke  CloseHandle, ebx
advance:
    mov     eax, [esi+SPI_NEXT]
    test    eax, eax
    jz      trimmed
    add     esi, eax
    jmp     nextProc
trimmed:
    cmp     deep, 0
    je      measure

    ; 1. system file cache (absent before XP SP2, so looked up at run time)
    invoke  GetModuleHandleW, OFFSET sKernel32
    invoke  GetProcAddress, eax, OFFSET aSetCache
    test    eax, eax
    jz      cacheFailed
    push    0
    push    -1
    push    -1
    call    eax
    test    eax, eax
    jnz     modified
cacheFailed:
    or      gFail, FAIL_CACHE
modified:
    ; 2. write modified pages to disk so that they become free to reuse
    invoke  MemoryCommand, 3
    test    eax, eax
    jns     standby
    or      gFail, FAIL_MODIFIED
standby:
    ; 3. empty the standby list (cached file data)
    invoke  MemoryCommand, 4
    test    eax, eax
    jns     measure
    or      gFail, FAIL_STANDBY
measure:
    invoke  ReadMemory                      ; wait until the figure settles
    mov     gAfter, eax
    mov     ebx, 10                         ; half a second at most
    xor     esi, esi
settle:
    invoke  Sleep, 50
    invoke  ReadMemory
    mov     ecx, eax
    sub     ecx, gAfter
    mov     gAfter, eax
    add     ecx, 16384                      ; moved less than 16 MB either way?
    cmp     ecx, 32768
    jbe     @F
    xor     esi, esi
    jmp     moving
@@: inc     esi
    cmp     esi, 2
    jae     settled
moving:
    dec     ebx
    jnz     settle
settled:
    ret
CleanCore ENDP

CleanThread PROC deep:DWORD
    invoke  CleanCore, deep
    invoke  PostMessageW, hMain, WM_DONE, deep, 0
    xor     eax, eax
    ret
CleanThread ENDP

; ======================================================= window contents

Px PROC units:DWORD                         ; 96-dpi units to pixels
    invoke  MulDiv, units, gDpi, 96
    ret
Px ENDP

; Control: creates a child window at scaled coordinates, eax = handle
Control PROC USES ebx esi edi pCls:DWORD, pText:DWORD, dwStyle:DWORD, x:DWORD, y:DWORD, w:DWORD, h:DWORD, id:DWORD
    LOCAL   ph:DWORD
    invoke  Px, x
    mov     ebx, eax
    invoke  Px, y
    mov     esi, eax
    invoke  Px, w
    mov     edi, eax
    invoke  Px, h
    mov     ph, eax
    invoke  CreateWindowExW, 0, pCls, pText, dwStyle, ebx, esi, edi, ph, hMain, id, hInst, 0
    mov     ebx, eax
    invoke  SendMessageW, ebx, 30h, hFontText, 1        ; WM_SETFONT
    mov     eax, ebx
    ret
Control ENDP

AddColumn PROC index:DWORD, pText:DWORD, units:DWORD, fmt:DWORD
    LOCAL   col:LVCOLUMNW
    invoke  Px, units
    mov     col.colwidth, eax
    mov     col.imask, 7                    ; format, width and text
    mov     eax, fmt
    mov     col.fmt, eax
    mov     eax, pText
    mov     col.pszText, eax
    invoke  SendMessageW, hList, LVM_INSERTCOLW, index, ADDR col
    ret
AddColumn ENDP

SetCell PROC row:DWORD, column:DWORD, pText:DWORD
    LOCAL   lvi:LVITEMW
    mov     eax, column
    mov     lvi.iSubItem, eax
    mov     eax, pText
    mov     lvi.pszText, eax
    invoke  SendMessageW, hList, LVM_SETTEXTW, row, ADDR lvi
    ret
SetCell ENDP

; ReadSelection: copies the selected app name to pDst, eax = row or -1
ReadSelection PROC USES ebx pDst:DWORD
    LOCAL   lvi:LVITEMW
    mov     eax, pDst
    mov     WORD PTR [eax], 0
    invoke  SendMessageW, hList, LVM_NEXTITEM, -1, 2
    mov     ebx, eax
    cmp     ebx, -1
    je      done
    mov     lvi.iSubItem, 0
    mov     eax, pDst
    mov     lvi.pszText, eax
    mov     lvi.cchTextMax, NAMELEN
    invoke  SendMessageW, hList, LVM_GETTEXTW, ebx, ADDR lvi
done:
    mov     eax, ebx
    ret
ReadSelection ENDP

UpdateUsage PROC USES ebx esi edi
    LOCAL   sUsed[32]:WORD
    LOCAL   sTotal[32]:WORD
    LOCAL   sAvail[32]:WORD
    LOCAL   text[128]:WORD
    invoke  ReadMemory
    mov     ebx, ecx
    mov     esi, edx
    cmp     ebx, gPercent
    mov     gPercent, ebx
    mov     edi, eax
    je      @F
    invoke  InvalidateRect, hBar, 0, 0
    mov     eax, edi
@@:
    mov     edi, eax
    invoke  FormatKB, edi, ADDR sAvail
    invoke  FormatKB, esi, ADDR sTotal
    sub     esi, edi
    invoke  FormatKB, esi, ADDR sUsed
    invoke  wsprintfW, ADDR text, OFFSET sFmtUsage, ADDR sUsed, ADDR sTotal, ebx, ADDR sAvail
    invoke  StrEqW, ADDR text, OFFSET gUsageText
    test    eax, eax
    jnz     done                            ; unchanged: avoid flicker
    invoke  lstrcpynW, OFFSET gUsageText, ADDR text, 128
    invoke  SetWindowTextW, hUsage, OFFSET gUsageText
done:
    ret
UpdateUsage ENDP

; DrawBar: flat usage bar - green, amber from 75%, red from 90%
DrawBar PROC USES ebx esi edi pDis:DWORD
    LOCAL   fill:WINRECT
    mov     esi, pDis
    mov     ebx, [esi+24]                   ; DRAWITEMSTRUCT.hDC
    add     esi, 28                         ; DRAWITEMSTRUCT.rcItem
    invoke  GetSysColorBrush, 15
    invoke  FillRect, ebx, esi, eax
    mov     eax, [esi].WINRECT.left
    mov     fill.left, eax
    mov     eax, [esi].WINRECT.top
    mov     fill.top, eax
    mov     eax, [esi].WINRECT.bottom
    mov     fill.bottom, eax
    mov     eax, [esi].WINRECT.right
    sub     eax, [esi].WINRECT.left
    invoke  MulDiv, eax, gPercent, 100
    add     eax, [esi].WINRECT.left
    mov     fill.right, eax
    mov     eax, 005C7F1Bh
    cmp     gPercent, 75
    jb      @F
    mov     eax, 000077C7h
    cmp     gPercent, 90
    jb      @F
    mov     eax, 001C2BC4h
@@: invoke  CreateSolidBrush, eax
    mov     edi, eax
    invoke  FillRect, ebx, ADDR fill, edi
    invoke  DeleteObject, edi
    invoke  GetSysColorBrush, 16
    invoke  FrameRect, ebx, esi, eax
    ret
DrawBar ENDP

; ClearRow: forgets what a row displayed, so it is written again
ClearRow PROC row:DWORD
    mov     eax, row
    imul    eax, eax, SIZEOF SHOWNROW
    add     eax, OFFSET gShown
    mov     [eax].SHOWNROW.sname[0], 0
    mov     [eax].SHOWNROW.skey, -1
    mov     [eax].SHOWNROW.sprocs, 0
    mov     [eax].SHOWNROW.snever, 0
    ret
ClearRow ENDP

; MemoryKey: eax = the figure as displayed, to tell whether it changed
MemoryKey PROC kbytes:DWORD
    mov     eax, kbytes
    cmp     eax, 1048576
    jb      asMB
    mov     ecx, 10
    mul     ecx
    shrd    eax, edx, 20
    or      eax, 80000000h
    ret
asMB:
    shr     eax, 10
    ret
MemoryKey ENDP

UpdateList PROC USES ebx esi edi
    LOCAL   shown:DWORD
    LOCAL   frozen:DWORD
    LOCAL   oldSel:DWORD
    LOCAL   newSel:DWORD
    LOCAL   lvi:LVITEMW
    LOCAL   text[32]:WORD
    invoke  BuildGroups
    test    eax, eax
    jz      done
    invoke  ReadSelection, OFFSET gSelName
    mov     oldSel, eax
    mov     newSel, -1

    xor     ebx, ebx                        ; rows with at least 1 MB
countRows:
    cmp     ebx, gCount
    jae     counted
    cmp     ebx, MAXROWS
    jae     counted
    mov     edx, gOrder[ebx*4]
    cmp     [edx].APPGROUP.kb, 1024
    jb      counted
    inc     ebx
    jmp     countRows
counted:
    mov     shown, ebx
    mov     frozen, 0
fit:
    invoke  SendMessageW, hList, LVM_COUNT, 0, 0
    cmp     eax, shown
    je      fill
    mov     ebx, eax
    cmp     frozen, 0
    jne     @F
    mov     frozen, 1
    invoke  SendMessageW, hList, 0Bh, 0, 0              ; WM_SETREDRAW off
@@: mov     eax, ebx
    cmp     eax, shown
    ja      removeRow
    invoke  ClearRow, ebx
    mov     eax, ebx
    mov     lvi.imask, 0
    mov     lvi.iItem, eax
    mov     lvi.iSubItem, 0
    invoke  SendMessageW, hList, LVM_INSERTITEMW, 0, ADDR lvi
    cmp     eax, -1
    je      show
    jmp     fit
removeRow:
    dec     eax
    invoke  SendMessageW, hList, LVM_DELETEITEM, eax, 0
    test    eax, eax
    jz      show
    jmp     fit
fill:
    xor     ebx, ebx
nextRow:
    cmp     ebx, shown
    jae     select
    mov     esi, gOrder[ebx*4]
    imul    edi, ebx, SIZEOF SHOWNROW       ; only touch cells that changed
    add     edi, OFFSET gShown
    invoke  StrEqW, esi, edi
    test    eax, eax
    jnz     @F
    invoke  lstrcpynW, edi, esi, NAMELEN
    invoke  SetCell, ebx, 0, edi
@@: mov     eax, [esi].APPGROUP.procs
    cmp     eax, [edi].SHOWNROW.sprocs
    je      @F
    mov     [edi].SHOWNROW.sprocs, eax
    invoke  wsprintfW, ADDR text, OFFSET sFmtNum, [esi].APPGROUP.procs
    invoke  SetCell, ebx, 1, ADDR text
@@: invoke  MemoryKey, [esi].APPGROUP.kb
    cmp     eax, [edi].SHOWNROW.skey
    je      @F
    mov     [edi].SHOWNROW.skey, eax
    invoke  FormatKB, [esi].APPGROUP.kb, ADDR text
    invoke  SetCell, ebx, 2, ADDR text
@@: invoke  IsNever, esi
    cmp     eax, [edi].SHOWNROW.snever
    je      @F
    mov     [edi].SHOWNROW.snever, eax
    mov     ecx, OFFSET sEmpty
    test    eax, eax
    jz      noMark
    mov     ecx, OFFSET sNever
noMark:
    invoke  SetCell, ebx, 3, ecx
@@: invoke  StrEqW, esi, OFFSET gSelName
    test    eax, eax
    jz      @F
    mov     newSel, ebx
@@: inc     ebx
    jmp     nextRow
select:                                     ; the selection follows the app
    mov     eax, newSel
    cmp     eax, oldSel
    je      show
    mov     lvi.stateMask, 3
    mov     lvi.state, 0
    invoke  SendMessageW, hList, LVM_SETSTATE, -1, ADDR lvi
    cmp     newSel, -1
    je      show
    mov     lvi.state, 3
    invoke  SendMessageW, hList, LVM_SETSTATE, newSel, ADDR lvi
show:
    cmp     frozen, 0
    je      done
    invoke  SendMessageW, hList, 0Bh, 1, 0
done:
    ret
UpdateList ENDP

; ============================================================== actions

StartClean PROC deep:DWORD
    LOCAL   tid:DWORD
    cmp     gBusy, 0
    jne     done
    mov     gBusy, 1
    invoke  EnableWindow, hBtnClean, 0
    invoke  EnableWindow, hBtnDeep, 0
    invoke  EnableWindow, hBtnNever, 0          ; the cleaner reads the list
    invoke  SetWindowTextW, hStatus, OFFSET sWorking
    invoke  CreateThread, 0, 0, OFFSET CleanThread, deep, 0, ADDR tid
    test    eax, eax
    jz      failed
    invoke  CloseHandle, eax
done:
    ret
failed:
    mov     gFail, FAIL_SNAPSHOT
    invoke  PostMessageW, hMain, WM_DONE, deep, 0
    ret
StartClean ENDP

; ReadSetting: eax = the stored number, or 0
ReadSetting PROC USES ebx pName:DWORD
    LOCAL   hKey:DWORD
    LOCAL   kind:DWORD
    LOCAL   value:DWORD
    LOCAL   cb:DWORD
    xor     ebx, ebx
    invoke  RegOpenKeyExW, 80000001h, OFFSET sRegKey, 0, 20019h, ADDR hKey
    test    eax, eax
    jnz     done
    mov     cb, 4
    invoke  RegQueryValueExW, hKey, pName, 0, ADDR kind, ADDR value, ADDR cb
    test    eax, eax
    jnz     close
    cmp     kind, 4                         ; REG_DWORD
    jne     close
    mov     ebx, value
close:
    invoke  RegCloseKey, hKey
done:
    mov     eax, ebx
    ret
ReadSetting ENDP

SaveSetting PROC pName:DWORD, value:DWORD
    LOCAL   hKey:DWORD
    invoke  RegCreateKeyExW, 80000001h, OFFSET sRegKey, 0, 0, 0, 2, 0, ADDR hKey, 0
    test    eax, eax
    jnz     done
    invoke  RegSetValueExW, hKey, pName, 0, 4, ADDR value, 4
    invoke  RegCloseKey, hKey
done:
    ret
SaveSetting ENDP

LoadSettings PROC
    mov     gAutoSet, AUTO_DEFAULT
    invoke  ReadSetting, OFFSET sRegHint
    mov     gHintShown, eax
    invoke  ReadSetting, OFFSET sRegValue
    test    eax, eax                        ; accept 1 to 99, else stay off
    jz      done
    cmp     eax, 99
    ja      done
    mov     gAutoPct, eax
    mov     gAutoSet, eax
done:
    ret
LoadSettings ENDP

; ToggleAuto: follows the check box and remembers the choice
ToggleAuto PROC
    invoke  SendMessageW, hAuto, 0F0h, 0, 0             ; BM_GETCHECK
    test    eax, eax
    jz      @F
    mov     eax, gAutoSet
@@: mov     gAutoPct, eax
    mov     gAutoWait, 0
    invoke  SaveSetting, OFFSET sRegValue, gAutoPct
    ret
ToggleAuto ENDP

; ============================================================ tray icon

; AddTray: puts the icon in the tray (again, if the taskbar restarted)
AddTray PROC
    mov     gTray.cbSize, SIZEOF NOTIFYDATA
    mov     eax, hMain
    mov     gTray.hWnd, eax
    mov     gTray.uID, 1
    mov     gTray.uCallback, WM_TRAY
    invoke  Shell_NotifyIconW, 2, OFFSET gTray          ; NIM_DELETE
    mov     gTray.uFlags, 7                 ; message, icon and tip
    invoke  Shell_NotifyIconW, 0, OFFSET gTray          ; NIM_ADD
    mov     gTrayOk, eax
    ret
AddTray ENDP

; UpdateTip: keeps the hover text current, only when the figure changes
UpdateTip PROC USES ebx
    LOCAL   sAvail[32]:WORD
    invoke  ReadMemory
    cmp     ecx, gTipPct
    je      done
    mov     gTipPct, ecx
    mov     ebx, ecx
    mov     ecx, eax
    invoke  FormatKB, ecx, ADDR sAvail
    invoke  wsprintfW, OFFSET gTray.szTip, OFFSET sFmtTip, ebx, ADDR sAvail
    cmp     gTrayOk, 0
    je      done
    mov     gTray.uFlags, 4                 ; NIF_TIP
    invoke  Shell_NotifyIconW, 1, OFFSET gTray          ; NIM_MODIFY
done:
    ret
UpdateTip ENDP

ShowBalloon PROC pText:DWORD
    cmp     gTrayOk, 0
    je      done
    invoke  lstrcpynW, OFFSET gTray.szInfo, pText, 256
    invoke  lstrcpynW, OFFSET gTray.szInfoTitle, OFFSET sTitle, 64
    mov     gTray.uTimeout, 10000
    mov     gTray.dwInfoFlags, 1            ; information
    mov     gTray.uFlags, 10h               ; NIF_INFO
    invoke  Shell_NotifyIconW, 1, OFFSET gTray
done:
    ret
ShowBalloon ENDP

; HideToTray: called when the window was minimized
HideToTray PROC
    cmp     gTrayOk, 0                      ; no icon: minimize as usual
    je      done
    invoke  ShowWindow, hMain, 0
    cmp     gHintShown, 0
    jne     done
    mov     gHintShown, 1
    invoke  SaveSetting, OFFSET sRegHint, 1
    invoke  ShowBalloon, OFFSET sTrayHint
done:
    ret
HideToTray ENDP

RestoreWindow PROC
    invoke  UpdateUsage
    invoke  UpdateList
    invoke  ShowWindow, hMain, 5
    invoke  IsIconic, hMain
    test    eax, eax
    jz      @F
    invoke  ShowWindow, hMain, 9
@@: invoke  SetForegroundWindow, hMain
    ret
RestoreWindow ENDP

TrayMenu PROC USES ebx esi
    LOCAL   pt[2]:DWORD
    LOCAL   text[64]:WORD
    invoke  CreatePopupMenu
    test    eax, eax
    jz      done
    mov     ebx, eax
    invoke  AppendMenuW, ebx, 0, ID_OPEN, OFFSET sMenuOpen
    invoke  SetMenuDefaultItem, ebx, ID_OPEN, 0
    invoke  AppendMenuW, ebx, 800h, 0, 0                ; separator
    xor     esi, esi
    cmp     gBusy, 0
    je      @F
    inc     esi                             ; grayed while cleaning
@@: invoke  AppendMenuW, ebx, esi, ID_CLEAN, OFFSET sBtnClean
    invoke  AppendMenuW, ebx, esi, ID_TRAYDEEP, OFFSET sBtnDeep
    invoke  wsprintfW, ADDR text, OFFSET sFmtAuto, gAutoSet
    xor     esi, esi
    cmp     gAutoPct, 0
    je      @F
    mov     esi, 8                          ; checked
@@: invoke  AppendMenuW, ebx, esi, ID_TRAYAUTO, ADDR text
    invoke  AppendMenuW, ebx, 800h, 0, 0
    invoke  AppendMenuW, ebx, 0, ID_EXIT, OFFSET sMenuExit
    invoke  GetCursorPos, ADDR pt
    invoke  SetForegroundWindow, hMain      ; so a click elsewhere closes it
    invoke  TrackPopupMenu, ebx, 2, pt[0], pt[4], 0, hMain, 0
    invoke  PostMessageW, hMain, 0, 0, 0
    invoke  DestroyMenu, ebx
done:
    ret
TrayMenu ENDP

; InitTray: loads the icon and lets Explorer reach an administrator window
InitTray PROC USES ebx esi
    invoke  GetSystemMetrics, 49
    mov     ebx, eax
    invoke  GetSystemMetrics, 50
    mov     esi, eax
    invoke  LoadImageW, hInst, 1, 1, ebx, esi, 0
    mov     gTray.hIcon, eax
    invoke  RegisterWindowMessageW, OFFSET sTaskbarMsg
    mov     gTaskbarMsg, eax
    invoke  GetModuleHandleW, OFFSET sUser32
    invoke  GetProcAddress, eax, OFFSET aMsgFilter      ; Vista and later
    test    eax, eax
    jz      @F
    mov     ebx, eax
    push    1
    push    gTaskbarMsg
    call    ebx
    push    1
    push    WM_TRAY
    call    ebx
    push    1
    push    WM_SHOWME
    call    ebx
@@: invoke  UpdateTip
    invoke  AddTray
    ret
InitTray ENDP

; StartupCommand: writes "path" /tray to pDst
StartupCommand PROC pDst:DWORD
    LOCAL   path[PATHLEN]:WORD
    invoke  GetModuleFileNameW, 0, ADDR path, PATHLEN
    invoke  wsprintfW, pDst, OFFSET sFmtRun, ADDR path
    ret
StartupCommand ENDP

; SetStartup: adds or removes the entry that Windows runs at sign-in
SetStartup PROC on:DWORD
    LOCAL   hKey:DWORD
    LOCAL   cmdline[PATHLEN+16]:WORD
    ; forget an "off" set in Task Manager, so the check box is the truth
    invoke  RegOpenKeyExW, 80000001h, OFFSET sApprovedKey, 0, 2, ADDR hKey
    test    eax, eax
    jnz     @F
    invoke  RegDeleteValueW, hKey, OFFSET sRunName
    invoke  RegCloseKey, hKey
@@: invoke  RegCreateKeyExW, 80000001h, OFFSET sRunKey, 0, 0, 0, 2, 0, ADDR hKey, 0
    test    eax, eax
    jnz     done
    cmp     on, 0
    je      remove
    invoke  StartupCommand, ADDR cmdline
    invoke  lstrlenW, ADDR cmdline
    lea     ecx, [eax*2+2]
    lea     edx, cmdline
    invoke  RegSetValueExW, hKey, OFFSET sRunName, 0, 1, edx, ecx
    jmp     close
remove:
    invoke  RegDeleteValueW, hKey, OFFSET sRunName
close:
    invoke  RegCloseKey, hKey
done:
    ret
SetStartup ENDP

; StartupState: eax = 1 if Windows starts this program at sign-in.
; If the program was moved, the entry is corrected.
StartupState PROC USES ebx
    LOCAL   hKey:DWORD
    LOCAL   cb:DWORD
    LOCAL   flags[4]:DWORD
    LOCAL   stored[PATHLEN+18]:WORD
    LOCAL   wanted[PATHLEN+16]:WORD
    xor     ebx, ebx
    invoke  RegOpenKeyExW, 80000001h, OFFSET sRunKey, 0, 20019h, ADDR hKey
    test    eax, eax
    jnz     done
    mov     cb, (PATHLEN+16)*2
    invoke  RegQueryValueExW, hKey, OFFSET sRunName, 0, 0, ADDR stored, ADDR cb
    push    eax
    invoke  RegCloseKey, hKey
    pop     eax
    test    eax, eax
    jnz     done
    mov     ecx, cb
    and     ecx, -2
    lea     edx, stored
    mov     WORD PTR [edx+ecx], 0
    invoke  RegOpenKeyExW, 80000001h, OFFSET sApprovedKey, 0, 20019h, ADDR hKey
    test    eax, eax
    jnz     enabled
    mov     flags[0], 0
    mov     cb, 16
    invoke  RegQueryValueExW, hKey, OFFSET sRunName, 0, 0, ADDR flags, ADDR cb
    invoke  RegCloseKey, hKey
    test    flags[0], 1                     ; turned off in Task Manager
    jnz     done
enabled:
    inc     ebx
    invoke  StartupCommand, ADDR wanted
    invoke  lstrcmpiW, ADDR stored, ADDR wanted
    test    eax, eax
    jz      done
    invoke  SetStartup, 1
done:
    mov     eax, ebx
    ret
StartupState ENDP

ToggleStartup PROC USES ebx
    invoke  SendMessageW, hStart, 0F0h, 0, 0            ; BM_GETCHECK
    mov     ebx, eax
    invoke  SetStartup, ebx
    invoke  StartupState
    push    eax
    invoke  SendMessageW, hStart, 0F1h, eax, 0          ; show what is true now
    pop     eax
    mov     ecx, OFFSET sNotSaved
    cmp     eax, ebx
    jne     @F
    mov     ecx, OFFSET sStartOff
    test    eax, eax
    jz      @F
    mov     ecx, OFFSET sStartOn
@@: invoke  SetWindowTextW, hStatus, ecx
    ret
ToggleStartup ENDP

; UpdateNever: the button says what a click would do for the selected app
UpdateNever PROC
    LOCAL   nm[NAMELEN]:WORD
    invoke  ReadSelection, ADDR nm
    invoke  IsNever, ADDR nm
    mov     ecx, OFFSET sBtnNever
    test    eax, eax
    jz      @F
    mov     ecx, OFFSET sBtnAllow
@@: cmp     ecx, gNeverText
    je      @F
    mov     gNeverText, ecx
    invoke  SetWindowTextW, hBtnNever, ecx
@@: ret
UpdateNever ENDP

ToggleNever PROC USES ebx
    LOCAL   nm[NAMELEN]:WORD
    LOCAL   text[256]:WORD
    invoke  ReadSelection, ADDR nm
    cmp     eax, -1
    jne     @F
    invoke  SetWindowTextW, hStatus, OFFSET sPickApp
    ret
@@: invoke  IsNever, ADDR nm
    xor     eax, 1
    mov     ebx, eax                        ; 1 = protect, 0 = allow again
    lea     ecx, nm
    invoke  SetNever, ecx, ebx
    mov     ecx, OFFSET sNotSaved
    test    eax, eax
    jz      report
    mov     ecx, OFFSET sFmtAllow
    test    ebx, ebx
    jz      report
    mov     ecx, OFFSET sFmtNever
report:
    lea     edx, nm
    invoke  wsprintfW, ADDR text, ecx, edx
    invoke  SetWindowTextW, hStatus, ADDR text
    invoke  UpdateList
    invoke  UpdateNever
    ret
ToggleNever ENDP

; AutoCheck: runs once a second, also while the window is minimized
AutoCheck PROC
    cmp     gAutoPct, 0
    je      done
    cmp     gBusy, 0
    jne     done
    cmp     gAutoWait, 0
    je      ready
    dec     gAutoWait
    ret
ready:
    invoke  ReadMemory
    cmp     ecx, gAutoPct
    jb      done
    mov     gAutoWait, AUTO_PAUSE
    mov     gWasAuto, 1
    invoke  StartClean, 0
done:
    ret
AutoCheck ENDP

ShowResult PROC USES ebx
    LOCAL   sFreed[32]:WORD
    LOCAL   sFrom[32]:WORD
    LOCAL   sTo[32]:WORD
    LOCAL   text[256]:WORD
    LOCAL   autoText[300]:WORD
    mov     gBusy, 0
    invoke  EnableWindow, hBtnClean, 1
    invoke  EnableWindow, hBtnDeep, 1
    invoke  EnableWindow, hBtnNever, 1
    invoke  UpdateUsage
    invoke  UpdateList
    test    gFail, FAIL_SNAPSHOT
    jz      @F
    mov     gWasAuto, 0
    invoke  SetWindowTextW, hStatus, OFFSET sSnapFail
    ret
@@: invoke  FormatKB, gBefore, ADDR sFrom
    invoke  FormatKB, gAfter, ADDR sTo
    cmp     gFail, 0
    je      complete
    invoke  wsprintfW, ADDR text, OFFSET sFmtPartial, gTrimmed, ADDR sTo, gFail
    jmp     show
complete:
    mov     ebx, gAfter
    sub     ebx, gBefore
    cmp     ebx, 10240                      ; under 10 MB is just noise
    jl      nothing
    invoke  FormatKB, ebx, ADDR sFreed
    invoke  wsprintfW, ADDR text, OFFSET sFmtFreed, ADDR sFreed, ADDR sFrom, ADDR sTo, gTrimmed
    jmp     show
nothing:
    invoke  wsprintfW, ADDR text, OFFSET sFmtNothing, ADDR sTo
show:
    cmp     gWasAuto, 0
    jne     automatic
    invoke  SetWindowTextW, hStatus, ADDR text
    invoke  IsWindowVisible, hMain
    test    eax, eax
    jnz     @F
    invoke  ShowBalloon, ADDR text
@@: ret
automatic:
    mov     gWasAuto, 0
    invoke  wsprintfW, ADDR autoText, OFFSET sFmtAutoDone, ADDR text
    invoke  SetWindowTextW, hStatus, ADDR autoText
    ret
ShowResult ENDP

DeepClean PROC
    LOCAL   path[520]:WORD
    cmp     gIsAdmin, 0
    je      elevate
    invoke  StartClean, 1
    ret
elevate:
    invoke  MessageBoxW, hMain, OFFSET sAskAdmin, OFFSET sTitle, 24h    ; Yes/No
    cmp     eax, 6
    jne     done
    invoke  GetModuleFileNameW, 0, ADDR path, 520
    invoke  ShellExecuteW, hMain, OFFSET sRunAs, ADDR path, OFFSET sArgDeepWin, 0, 1
    cmp     eax, 32
    jle     done                            ; the user said no: stay open
    invoke  DestroyWindow, hMain
done:
    ret
DeepClean ENDP

OpenStartup PROC
    LOCAL   path[260]:WORD
    invoke  ShellExecuteW, hMain, OFFSET sOpen, OFFSET sUriStartup, 0, 0, 1
    cmp     eax, 32
    jg      done
    invoke  ShellExecuteW, hMain, OFFSET sOpen, OFFSET sMsconfig, 0, 0, 1
    cmp     eax, 32
    jg      done
    invoke  ExpandEnvironmentStringsW, OFFSET sMsconfig64, ADDR path, 260
    invoke  ShellExecuteW, hMain, OFFSET sOpen, ADDR path, 0, 0, 1
done:
    ret
OpenStartup ENDP

; CloseEnumProc: politely closes main windows that belong to gCloseName
CloseEnumProc PROC USES ebx hwnd:DWORD, lParam:DWORD
    LOCAL   pid:DWORD
    LOCAL   nm[NAMELEN]:WORD
    invoke  IsWindowVisible, hwnd
    test    eax, eax
    jz      next
    invoke  GetWindow, hwnd, 4              ; skip windows owned by others
    test    eax, eax
    jnz     next
    invoke  GetWindowLongW, hwnd, -20       ; skip tool windows
    test    eax, 80h
    jnz     next
    mov     pid, 0
    invoke  GetWindowThreadProcessId, hwnd, ADDR pid
    invoke  NameOfPid, gCloseSnap, pid, ADDR nm
    test    eax, eax
    jz      next
    invoke  StrEqW, ADDR nm, OFFSET gCloseName
    test    eax, eax
    jz      next
    invoke  PostMessageW, hwnd, 10h, 0, 0   ; WM_CLOSE
    test    eax, eax
    jz      next
    inc     gCloseCnt
next:
    mov     eax, 1
    ret
CloseEnumProc ENDP

CloseApp PROC
    LOCAL   text[256]:WORD
    invoke  ReadSelection, OFFSET gCloseName
    cmp     eax, -1
    jne     @F
    invoke  SetWindowTextW, hStatus, OFFSET sPickApp
    ret
@@: invoke  lstrcmpiW, OFFSET gCloseName, OFFSET sExplorer
    test    eax, eax
    jz      system
    invoke  lstrcmpiW, OFFSET gCloseName, OFFSET sFrameHost
    test    eax, eax
    jz      system
    invoke  wsprintfW, ADDR text, OFFSET sFmtConfirm, OFFSET gCloseName
    invoke  MessageBoxW, hMain, ADDR text, OFFSET sTitle, 134h  ; Yes/No, No is default
    cmp     eax, 6
    jne     done
    invoke  Snapshot, OFFSET gUiSnap
    test    eax, eax
    jz      done
    mov     gCloseSnap, eax
    mov     gCloseCnt, 0
    invoke  EnumWindows, OFFSET CloseEnumProc, 0
    mov     ecx, OFFSET sFmtClosing
    cmp     gCloseCnt, 0
    jne     report
    mov     ecx, OFFSET sFmtNoWindow
    jmp     report
system:
    mov     ecx, OFFSET sFmtSystem
report:
    invoke  wsprintfW, ADDR text, ecx, OFFSET gCloseName
    invoke  SetWindowTextW, hStatus, ADDR text
done:
    ret
CloseApp ENDP

; ============================================================== window

; TrackForeground: remembers which other program the user worked with last
TrackForeground PROC
    LOCAL   pid:DWORD
    LOCAL   shellPid:DWORD
    mov     pid, 0
    mov     shellPid, 0
    invoke  GetShellWindow
    test    eax, eax
    jz      @F
    mov     ecx, eax
    invoke  GetWindowThreadProcessId, ecx, ADDR shellPid
@@: invoke  GetForegroundWindow
    test    eax, eax
    jz      done
    mov     ecx, eax
    invoke  GetWindowThreadProcessId, ecx, ADDR pid
    mov     eax, pid
    test    eax, eax
    jz      done
    cmp     eax, gOwnPid
    je      done
    cmp     eax, shellPid                   ; clicking the taskbar or tray
    je      done
    mov     gFgPid, eax
done:
    ret
TrackForeground ENDP

BuildWindow PROC USES ebx
    LOCAL   text[64]:WORD
    invoke  Px, 15
    neg     eax
    invoke  CreateFontW, eax, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, OFFSET sFont
    mov     hFontText, eax
    invoke  Px, 26
    neg     eax
    invoke  CreateFontW, eax, 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 5, 0, OFFSET sFont
    mov     hFontBig, eax

    invoke  Control, OFFSET sStatic, OFFSET sTitle, WS_CHILD_VIS, 20, 12, 520, 36, -1
    invoke  SendMessageW, eax, 30h, hFontBig, 1
    invoke  Control, OFFSET sStatic, 0, WS_CHILD_VIS, 20, 54, 520, 22, -1
    mov     hUsage, eax
    invoke  Control, OFFSET sStatic, 0, WS_CHILD_VIS or 0Dh, 20, 80, 520, 16, -1
    mov     hBar, eax
    invoke  Control, OFFSET sButton, OFFSET sBtnClean, WS_CHILD_VIS or WS_TAB or 1, 20, 110, 150, 34, ID_CLEAN
    mov     hBtnClean, eax
    invoke  Control, OFFSET sButton, OFFSET sBtnDeep, WS_CHILD_VIS or WS_TAB, 180, 110, 150, 34, ID_DEEP
    mov     hBtnDeep, eax
    invoke  Control, OFFSET sButton, OFFSET sBtnStartup, WS_CHILD_VIS or WS_TAB, 390, 110, 150, 34, ID_STARTUP
    invoke  LoadSettings
    invoke  wsprintfW, ADDR text, OFFSET sFmtAuto, gAutoSet
    invoke  Control, OFFSET sButton, ADDR text, WS_CHILD_VIS or WS_TAB or 3, 20, 152, 325, 24, ID_AUTO
    mov     hAuto, eax
    cmp     gAutoPct, 0
    je      @F
    invoke  SendMessageW, hAuto, 0F1h, 1, 0             ; BM_SETCHECK
@@: invoke  Control, OFFSET sButton, OFFSET sBtnStart, WS_CHILD_VIS or WS_TAB or 3, 380, 152, 160, 24, ID_START
    mov     hStart, eax
    invoke  StartupState
    invoke  SendMessageW, hStart, 0F1h, eax, 0          ; BM_SETCHECK
    invoke  LoadNever
    invoke  Control, OFFSET sStatic, OFFSET sReady, WS_CHILD_VIS, 20, 184, 520, 44, -1
    mov     hStatus, eax
    ; report view, single selection, selection always visible, no header sorting
    invoke  Control, OFFSET sListView, 0, WS_CHILD_VIS or WS_TAB or 0080800Dh, 20, 234, 520, 240, ID_LIST
    mov     hList, eax
    invoke  SendMessageW, hList, LVM_SETEXSTYLE, 10020h, 10020h ; full row, double buffer
    invoke  AddColumn, 0, OFFSET sColApp, 230, 0
    invoke  AddColumn, 1, OFFSET sColProcs, 90, 1
    invoke  AddColumn, 2, OFFSET sColMem, 90, 1
    invoke  AddColumn, 3, OFFSET sColClean, 80, 2
    invoke  Control, OFFSET sButton, OFFSET sBtnClose, WS_CHILD_VIS or WS_TAB, 20, 486, 170, 34, ID_CLOSEAPP
    mov     hBtnClose, eax
    invoke  Control, OFFSET sButton, OFFSET sBtnNever, WS_CHILD_VIS or WS_TAB, 200, 486, 170, 34, ID_NEVER
    mov     hBtnNever, eax
    mov     gNeverText, OFFSET sBtnNever
    invoke  Control, OFFSET sStatic, OFFSET sHint, WS_CHILD_VIS, 384, 484, 156, 42, -1

    cmp     gIsAdmin, 0
    jne     @F
    invoke  SendMessageW, hBtnDeep, 160Ch, 0, 1         ; shield icon
@@: invoke  UpdateUsage
    invoke  UpdateList
    invoke  InitTray
    invoke  SetTimer, hMain, 1, 1000, 0
    ret
BuildWindow ENDP

WndProc PROC USES ebx esi edi hwnd:DWORD, uMsg:DWORD, wParam:DWORD, lParam:DWORD
    mov     eax, uMsg
    cmp     eax, 1
    je      onCreate
    cmp     eax, 113h
    je      onTimer
    cmp     eax, 111h
    je      onCommand
    cmp     eax, WM_DONE
    je      onDone
    cmp     eax, 2Bh                        ; WM_DRAWITEM
    je      onDrawItem
    cmp     eax, 138h                       ; WM_CTLCOLORSTATIC
    je      onColor
    cmp     eax, 135h                       ; WM_CTLCOLORBTN
    je      onColor
    cmp     eax, 2
    je      onDestroy
    cmp     eax, 5                          ; WM_SIZE
    je      onSize
    cmp     eax, 4Eh                        ; WM_NOTIFY
    je      onNotify
    cmp     eax, WM_TRAY
    je      onTray
    cmp     eax, WM_SHOWME
    je      onShowMe
    cmp     eax, gTaskbarMsg
    je      onTaskbar
other:
    invoke  DefWindowProcW, hwnd, uMsg, wParam, lParam
    ret
onCreate:
    mov     eax, hwnd
    mov     hMain, eax
    invoke  BuildWindow
    jmp     zero
onTimer:
    invoke  TrackForeground
    invoke  AutoCheck
    invoke  UpdateTip
    cmp     gBusy, 0
    jne     zero
    cmp     gTrayOk, 0                      ; taskbar was not ready yet
    jne     @F
    invoke  AddTray
@@: invoke  IsIconic, hwnd                  ; minimized or hidden: no work
    test    eax, eax
    jnz     zero
    invoke  IsWindowVisible, hwnd
    test    eax, eax
    jz      zero
    invoke  UpdateUsage
    inc     gTick                           ; list: every 3 s in front,
    invoke  GetForegroundWindow             ; every 10 s behind others
    mov     ecx, 3
    cmp     eax, hwnd
    je      @F
    mov     ecx, 10
@@: cmp     gTick, ecx
    jb      zero
    mov     gTick, 0
    invoke  UpdateList
    jmp     zero
onCommand:
    mov     eax, wParam
    cmp     eax, ID_CLEAN                   ; high word 0 = clicked
    jne     @F
    invoke  StartClean, 0
    jmp     zero
@@: cmp     eax, ID_DEEP
    jne     @F
    invoke  DeepClean
    jmp     zero
@@: cmp     eax, ID_STARTUP
    jne     @F
    invoke  OpenStartup
    jmp     zero
@@: cmp     eax, ID_AUTO
    jne     @F
    invoke  ToggleAuto
    jmp     zero
@@: cmp     eax, ID_START
    jne     @F
    invoke  ToggleStartup
    jmp     zero
@@: cmp     eax, ID_NEVER
    jne     @F
    invoke  ToggleNever
    jmp     zero
@@: cmp     eax, ID_OPEN
    je      onShowMe
    cmp     eax, ID_TRAYDEEP
    jne     @F
    invoke  RestoreWindow
    invoke  DeepClean
    jmp     zero
@@: cmp     eax, ID_TRAYAUTO
    jne     @F
    xor     ecx, ecx
    cmp     gAutoPct, 0
    sete    cl
    invoke  SendMessageW, hAuto, 0F1h, ecx, 0           ; BM_SETCHECK
    invoke  ToggleAuto
    jmp     zero
@@: cmp     eax, ID_EXIT
    jne     @F
    invoke  DestroyWindow, hwnd
    jmp     zero
@@: cmp     eax, ID_CLOSEAPP
    jne     zero
    invoke  CloseApp
    jmp     zero
onDone:
    invoke  ShowResult
    jmp     zero
onNotify:
    mov     ecx, lParam
    cmp     DWORD PTR [ecx+4], ID_LIST
    jne     other
    cmp     DWORD PTR [ecx+8], -101         ; LVN_ITEMCHANGED
    jne     other
    test    DWORD PTR [ecx+28], 8           ; selection, not text
    jz      zero
    invoke  UpdateNever
    jmp     zero
onSize:
    cmp     wParam, 1                       ; minimized
    jne     other
    invoke  HideToTray
    jmp     zero
onTray:
    cmp     lParam, 202h                    ; left button released
    je      onShowMe
    cmp     lParam, 205h                    ; right button released
    jne     zero
    invoke  TrayMenu
    jmp     zero
onShowMe:
    invoke  RestoreWindow
    jmp     zero
onTaskbar:
    cmp     uMsg, 0
    je      other
    invoke  AddTray
    jmp     zero
onDrawItem:
    invoke  DrawBar, lParam
    mov     eax, 1
    ret
onColor:
    invoke  SetBkMode, wParam, 1
    invoke  GetSysColorBrush, 5
    ret
onDestroy:
    invoke  KillTimer, hwnd, 1
    invoke  Shell_NotifyIconW, 2, OFFSET gTray          ; NIM_DELETE
    invoke  PostQuitMessage, 0
zero:
    xor     eax, eax
    ret
WndProc ENDP

RunWindow PROC USES ebx esi edi
    LOCAL   wc:WNDCLASSEXW
    LOCAL   msg:WINMSG
    LOCAL   rc:WINRECT
    LOCAL   icc[2]:DWORD
    cmp     gIsAdmin, 0                     ; already open: show that window
    jne     create
    invoke  FindWindowW, OFFSET sClass, 0
    test    eax, eax
    jz      create
    cmp     gStartTray, 0                   ; sign-in start: already running
    jne     done
    mov     ebx, eax
    invoke  AllowSetForegroundWindow, -1
    invoke  PostMessageW, ebx, WM_SHOWME, 0, 0
    test    eax, eax
    jz      create
    ret
create:
    mov     icc[0], 8
    mov     icc[4], 1                       ; list view
    invoke  InitCommonControlsEx, ADDR icc
    invoke  GetDC, 0
    mov     ebx, eax
    invoke  GetDeviceCaps, ebx, 88
    mov     gDpi, eax
    invoke  ReleaseDC, 0, ebx

    lea     edi, wc
    mov     ecx, SIZEOF WNDCLASSEXW / 4
    xor     eax, eax
    cld
    rep     stosd
    mov     wc.cbSize, SIZEOF WNDCLASSEXW
    mov     wc.lpfnWndProc, OFFSET WndProc
    mov     eax, hInst
    mov     wc.hInstance, eax
    invoke  LoadIconW, hInst, 1
    mov     wc.hIcon, eax
    invoke  LoadCursorW, 0, 32512
    mov     wc.hCursor, eax
    mov     wc.hbrBackground, 6             ; COLOR_WINDOW + 1
    mov     wc.lpszClassName, OFFSET sClass
    invoke  RegisterClassExW, ADDR wc
    test    eax, eax
    jz      done

    mov     rc.left, 0
    mov     rc.top, 0
    invoke  Px, 560
    mov     rc.right, eax
    invoke  Px, 534
    mov     rc.bottom, eax
    ; caption, system menu, minimize, clip children; fixed size
    invoke  AdjustWindowRectEx, ADDR rc, 02CA0000h, 0, 0
    mov     esi, rc.right
    sub     esi, rc.left
    mov     edi, rc.bottom
    sub     edi, rc.top
    invoke  GetSystemMetrics, 0             ; centre on the main screen
    sub     eax, esi
    sar     eax, 1
    mov     rc.left, eax
    invoke  GetSystemMetrics, 1
    sub     eax, edi
    sar     eax, 1
    jns     @F
    xor     eax, eax
@@: mov     rc.top, eax
    mov     ebx, OFFSET sTitle
    cmp     gIsAdmin, 0
    je      @F
    mov     ebx, OFFSET sTitleAdmin
@@: invoke  CreateWindowExW, 0, OFFSET sClass, ebx, 02CA0000h, rc.left, rc.top, esi, edi, 0, 0, hInst, 0
    test    eax, eax
    jz      done
    cmp     gStartTray, 0
    jne     pump
    invoke  ShowWindow, hMain, 1
    invoke  UpdateWindow, hMain
    invoke  SetFocus, hBtnClean
    cmp     gStartDeep, 0
    je      pump
    cmp     gIsAdmin, 0
    je      pump
    invoke  StartClean, 1
pump:
    invoke  GetMessageW, ADDR msg, 0, 0, 0
    cmp     eax, 0
    jle     done
    invoke  IsDialogMessageW, hMain, ADDR msg
    test    eax, eax
    jnz     pump
    invoke  TranslateMessage, ADDR msg
    invoke  DispatchMessageW, ADDR msg
    jmp     pump
done:
    ret
RunWindow ENDP

; ========================================================= entry point

Main PROC USES ebx esi
    LOCAL   argc:DWORD
    invoke  GetModuleHandleW, 0
    mov     hInst, eax
    invoke  GetCurrentProcessId
    mov     gOwnPid, eax
    invoke  EnablePriv, OFFSET sPrivQuota
    invoke  EnablePriv, OFFSET sPrivDebug
    invoke  EnablePriv, OFFSET sPrivProfile
    mov     gIsAdmin, eax                   ; only administrators get this one
    invoke  TrackForeground

    mov     argc, 0
    invoke  GetCommandLineW
    mov     ecx, eax
    invoke  CommandLineToArgvW, ecx, ADDR argc
    test    eax, eax
    jz      window
    cmp     argc, 2
    jb      window
    mov     esi, [eax+4]
    xor     ebx, ebx
    invoke  lstrcmpiW, esi, OFFSET sArgClean
    test    eax, eax
    jz      silent
    inc     ebx
    invoke  lstrcmpiW, esi, OFFSET sArgDeep
    test    eax, eax
    jz      silent
    invoke  lstrcmpiW, esi, OFFSET sArgTray
    test    eax, eax
    jnz     @F
    mov     gStartTray, 1
@@: invoke  lstrcmpiW, esi, OFFSET sArgDeepWin
    test    eax, eax
    jnz     window
    mov     gStartDeep, 1
window:
    invoke  RunWindow
    xor     eax, eax
    ret
silent:
    invoke  LoadNever
    invoke  CleanCore, ebx
    mov     eax, gFail
    ret
Main ENDP

Start PROC
    invoke  Main
    invoke  ExitProcess, eax
Start ENDP

END Start
