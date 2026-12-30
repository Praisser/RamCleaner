# RAM Cleaner

A tiny RAM cleaner for Windows, written in x86 assembly (MASM). It leaves busy apps alone, and there is nothing to install.

**Status: beta.** It has only been tested on one 64-bit Windows 11 PC.

## Launch

Download `RamCleaner.exe` from the [Releases page](https://github.com/Praisser/RamCleaner/releases), then double-click it. You can also [build it yourself](#build-it-yourself).

Windows may say "Windows protected your PC", because the file is not signed. Choose **More info**, then **Run anyway**.

## Buttons

| Button | What it does |
|---|---|
| Clean RAM | Takes back idle memory from running programs. The program you used last is left alone, and so are busy programs and ones using under 15 MB, because they would load it straight back. |
| Deep clean | Does the same, then writes out modified memory and empties the Windows file cache. Needs administrator rights: say Yes to the restart and the deep clean starts by itself. |
| Clean automatically | Off by default. When ticked, runs Clean RAM whenever RAM reaches 85% full, at most once every 5 minutes. RAM Cleaner has to be open, but it can be hidden in the tray. |
| Start with Windows | Off by default. When ticked, RAM Cleaner starts hidden by the clock each time you sign in. |
| Startup apps... | Opens the Windows page where you can stop programs from starting with the PC. |
| Close selected app | Politely asks the app you picked in the list to close. Save your work first. |
| Never clean this app | Protects the app you picked in the list from every kind of clean. The Cleaning column shows "never". Pick it again and click **Allow cleaning again** to undo. |

It does not delete files, change services or force programs to quit.

## Tray icon

Minimize the window and it hides next to the clock. Click the icon to bring it back, or right-click it for Clean RAM, Deep clean, automatic cleaning and Exit. Hover over it to see how full RAM is. The X button closes the program completely.

Windows 11 may put the icon behind the **^** arrow. Drag it onto the taskbar to keep it in view.

## What to expect

- It helps when RAM is nearly full. With plenty of RAM available, you will not notice a difference.
- Programs may be slower for a few seconds after a clean, while they load back what they need.
- Windows compresses some of the memory it takes back, so the "Memory Compression" row can grow after a clean.
- The lasting fixes are closing apps you do not need and turning off startup apps.

## Without a window

`RamCleaner.exe /clean` and `RamCleaner.exe /deep` clean and exit. Exit code 0 means every step worked. Otherwise it is a sum of: 1 file cache refused, 2 modified memory refused, 4 standby cache refused, 8 process list unavailable.

## Settings

The automatic cleaning choice, and whether the tray hint has been shown, are stored in the registry under `HKCU\Software\RamCleaner`. To use a level other than 85%, set `AutoCleanPercent` there to a number from 1 to 99.

The never-clean list is stored under `HKCU\Software\RamCleaner\NeverClean`, up to 64 apps. To remove an app that is not running, delete its entry there.

If you move `RamCleaner.exe`, open it once from the new place so that Start with Windows finds it.

## Windows versions

One 32-bit program for both 32-bit and 64-bit Windows. It is built to load on Windows XP SP2 and later, but has only been tested on 64-bit Windows 11. On XP, Deep clean can only empty the file cache.

## Build it yourself

Run `build.cmd`. It needs Visual Studio with the C++ tools and a Windows SDK. The code is in `RamCleaner.asm`.

## License

[MIT](LICENSE)
