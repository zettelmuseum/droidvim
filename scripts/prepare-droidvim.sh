#!/usr/bin/env bash
set -euo pipefail

APP_DIR="${1:-droidvim}"
python3 - "$APP_DIR" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
gradle = root / "build.gradle"
s = gradle.read_text()

replacements = [
    ("'compileSdk'  : 34", "'compileSdk'  : 36"),
    ("'targetSdk'   : 28", "'targetSdk'   : 36"),
    ("// 'NDK'         : '21.4.7075529',", "'NDK'         : '30.0.16248370',"),
    ("'kotlin'           : '1.9.0'", "'kotlin'           : '2.2.21'"),
    ("classpath 'com.android.tools.build:gradle:8.1.4'",
     "classpath 'com.android.tools.build:gradle:8.13.2'"),
    ("abiX86 = true", "abiX86 = false"),
]
for old, new in replacements:
    if old not in s:
        if new not in s:
            raise SystemExit(f"Expected Gradle setting not found: {old}")
    else:
        s = s.replace(old, new, 1)

# The obsolete android-sdk-manager plugin is unnecessary with modern AGP/SDK
# installations and fails when ANDROID_HOME is set on current CI runners.
s, n = re.subn(r"\nsubprojects\s*\{.*?\n\}\n\n(?=tasks\.register\('clean')", "\n\n", s, count=1, flags=re.S)
if n != 1:
    raise SystemExit("Could not remove obsolete subprojects/android-sdk-manager block")
gradle.write_text(s)

module = root / "term" / "build.gradle"
s = module.read_text()
for old, new in [
    ("abiFilters 'arm64-v8a', 'armeabi-v7a'", "abiFilters 'arm64-v8a'"),
    ("include 'arm64-v8a', 'armeabi-v7a'", "include 'arm64-v8a'"),
]:
    if old not in s:
        if new not in s:
            raise SystemExit(f"Expected ABI setting not found in term/build.gradle: {old}")
    else:
        s = s.replace(old, new, 1)
module.write_text(s)

application_mk = root / "term" / "src" / "main" / "jni" / "Application.mk"
s = application_mk.read_text()
s = re.sub(r"^APP_PLATFORM\s*=.*$", "APP_PLATFORM := android-21", s, flags=re.M)
s = re.sub(r"^APP_ABI\s*=.*$", "APP_ABI := arm64-v8a", s, flags=re.M)
if "APP_LDFLAGS" in s:
    s = re.sub(r"^APP_LDFLAGS\s*=.*$", "APP_LDFLAGS += -Wl,-z,max-page-size=16384", s, flags=re.M)
else:
    s += "\nAPP_LDFLAGS += -Wl,-z,max-page-size=16384\n"
application_mk.write_text(s)

wrapper = root / "gradle" / "wrapper" / "gradle-wrapper.properties"
s = wrapper.read_text()
s = re.sub(r"^distributionUrl=.*$",
           "distributionUrl=https\\://services.gradle.org/distributions/gradle-8.14.8-bin.zip",
           s, flags=re.M)
wrapper.write_text(s)

(root / "gradle.properties").write_text("""org.gradle.jvmargs=-Xmx4g -Dfile.encoding=UTF-8
org.gradle.caching=true
org.gradle.parallel=true
android.useAndroidX=true
android.enableJetifier=false
android.defaults.buildfeatures.buildconfig=true
android.nonTransitiveRClass=false
android.nonFinalResIds=false
kotlin.code.style=official
""")

# Python/Lua/Perl/Ruby/Tcl support is deliberately not included in this build.
python_stub = root / "term" / "src" / "vim" / "jniLibs" / "arm64-v8a" / "libsw.vim.python.so"
python_stub.unlink(missing_ok=True)
print("Prepared DroidVim: API 36, NDK r30, Gradle/AGP current, arm64-v8a only.")
PY
