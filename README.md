# DroidVim – arm64 build

Dieses Repository enthält die Build-Konfiguration für eine schlanke DroidVim-APK auf Basis des Mirrors [bilbodabbinz361/droidvim](https://github.com/bilbodabbinz361/droidvim).

## Build-Ziel

- Android 16 SDK: `compileSdk 36`, `targetSdk 36`
- Android NDK r30 LTS
- ausschließlich `arm64-v8a`
- aktueller Vim-Quellcode aus `vim/vim` (Upstream-Master zum Build-Zeitpunkt)
- Python-, Python-3-, Lua-, Perl-, Ruby- und Tcl-Interpreter deaktiviert
- frische Vim-Runtime-Dateien aus demselben Vim-Checkout
- 16-KiB-ELF-Load-Ausrichtung für das neu gebaute Vim und xxd

Die vorhandene DroidVim-Terminalintegration und ihre notwendigen Shell-/Storage-Komponenten bleiben erhalten. Nicht benötigte Architekturvarianten werden nicht in die APK gepackt.

## Build starten

Ein Push auf `main` oder ein manueller Start unter **Actions → DroidVim arm64 APK** startet den Build.

Nach erfolgreichem Build liegt die APK:
1. als GitHub Actions Artifact `DroidVim-arm64` und
2. als Asset eines Releases mit dem Tag `droidvim-arm64-<Vim-Commit>`

Die Build-Skripte laden den Mirror und den aktuellen Vim-Quellcode beim Build. Dadurch werden keine alten, mehrere Jahre alten Vim-Binärdateien weiterverwendet.

## Quellen und Lizenz

DroidVim basiert auf dem Apache-2.0-lizenzierten Projekt-Mirror. Vim ist unter seiner Vim-Lizenz verfügbar. Die jeweiligen Lizenz- und NOTICE-Dateien werden mit dem Upstream-Projekt übernommen.
