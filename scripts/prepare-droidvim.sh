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
    ("'versionName' : '1.0.0'", "'versionName' : '1.0.2'"),
    ("'versionName' : '1.0.1'", "'versionName' : '1.0.2'"),
    ("'versionCode' : 1", "'versionCode' : 3"),
    ("'versionCode' : 2", "'versionCode' : 3"),
    ("'compileSdk'  : 34", "'compileSdk'  : 36"),
    ("'targetSdk'   : 28", "'targetSdk'   : 36"),
    ("// 'NDK'         : '21.4.7075529',", "'NDK'         : '30.0.16248370',"),
    ("'kotlin'           : '1.9.0'", "'kotlin'           : '2.2.21'"),
    ("classpath 'com.android.tools.build:gradle:8.1.4'",
     "classpath 'com.android.tools.build:gradle:8.13.2'"),
    ("abiX86 = true", "abiX86 = false"),
    ("abiArm = true", "abiArm = false"),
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

# Force the sole ABI in every Android module. The upstream project otherwise
# builds ARMv7 and x86 variants and packages their native assets in the APK.
for module in (root / "term" / "build.gradle", root / "libtermexec" / "build.gradle"):
    s = module.read_text()
    # Filter both compiled JNI targets and prebuilt jniLibs source directories.
    s = re.sub(r"(defaultConfig\s*\{)", r"\1\n        ndk { abiFilters 'arm64-v8a' }", s, count=1)
    s = s.replace("if (abiArm) abiFilters 'arm64-v8a', 'armeabi-v7a'",
                  "abiFilters 'arm64-v8a'")
    s = s.replace("if (abiX86) abiFilters 'x86_64', 'x86'", "")
    s = s.replace("if (abiArm) include 'arm64-v8a', 'armeabi-v7a'",
                  "include 'arm64-v8a'")
    s = s.replace("if (abiX86) include 'x86_64', 'x86'", "")
    module.write_text(s)

# Configure release APK signing and preserve raw runtime archives.
# TermVimInstaller resolves these resources dynamically with
# Resources.getIdentifier(), which resource shrinking may not recognize.
release_gradle = root / "term" / "build.gradle"
s = release_gradle.read_text()
if "shrinkResources false" not in s:
    s, n = re.subn(r"shrinkResources\s+true", "shrinkResources false", s, count=1)
    if n != 1:
        raise SystemExit("Could not disable unsafe Android resource shrinking")
if "signingConfig signingConfigs.debug" not in s:
    s, n = re.subn(r"(buildTypes\s*\{\s*release\s*\{)",
                   r"\1\n            signingConfig signingConfigs.debug", s, count=1)
    if n != 1:
        raise SystemExit("Could not configure release APK signing")
release_gradle.write_text(s)

# Remove the upstream optional Vim-Python bridge from all source-set locations.
for python_lib in root.glob("term/**/libsw.vim.python.so"):
    python_lib.unlink()

application_mk = root / "term" / "src" / "main" / "jni" / "Application.mk"
s = application_mk.read_text()
s = re.sub(r"^APP_PLATFORM\s*=.*$", "APP_PLATFORM := android-21", s, flags=re.M)
s = re.sub(r"^APP_ABI\s*=.*$", "APP_ABI := arm64-v8a", s, flags=re.M)
if "-Wl,-z,max-page-size=16384" not in s:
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

# Make the Vim runtime installer reliable. The upstream fast path invokes
# BusyBox tar without checking its exit status; on some BusyBox builds the
# -J xz option is unavailable. Use the already bundled Commons Compress XZ
# implementation for both .tar.xz and .so XZ archives, then verify the install.
installer = root / "term" / "src" / "main" / "java" / "jackpal" / "androidterm" / "TermVimInstaller.java"
s = installer.read_text()

# Do not hide decompression or ZIP errors. Missing optional streams are still
# handled by the existing null checks; an actual archive failure must abort
# the install so that the version marker is never written.
old = '''        } catch (IOException e) {
            e.printStackTrace();
        }
    }

    @SuppressLint("StaticFieldLeak")'''
new = '''        } catch (IOException e) {
            throw new IllegalStateException("Unable to extract TAR archive into " + path, e);
        }
    }

    @SuppressLint("StaticFieldLeak")'''
if old not in s: raise SystemExit("Could not locate installTar error handler")
s = s.replace(old, new, 1)

old = '''        } catch (Exception e) {
            e.printStackTrace();
        } finally {
            mProgressToast = false;
        }
    }

    static public boolean setupStorageSymlinks'''
new = '''        } catch (Exception e) {
            throw new IllegalStateException("Unable to extract archive " + in + " into " + outDir, e);
        } finally {
            mProgressToast = false;
        }
    }

    static public boolean setupStorageSymlinks'''
if old not in s: raise SystemExit("Could not locate extractXZ error handler")
s = s.replace(old, new, 1)

old = '''            zin.close();
        } catch (Exception e) {
            e.printStackTrace();
        }
    }

    static String getArch()'''
new = '''            zin.close();
        } catch (Exception e) {
            throw new IllegalStateException("Unable to extract ZIP archive into " + dstDir, e);
        }
    }

    static String getArch()'''
if old not in s: raise SystemExit("Could not locate installZip error handler")
s = s.replace(old, new, 1)

# Installation must be retried after an incomplete first attempt. The version
# marker, not the mere existence of a partially-created bin directory, is the
# reliable indication that the first install completed.
old = '        boolean first = !new File(TermService.getAPPFILES() + "/bin").isDirectory();'
new = '''        boolean first = !new File(versionPath + "/version").isFile()
                || !new File(path + "/bin").isDirectory();'''
if old not in s: raise SystemExit("Could not locate first-install detection")
s = s.replace(old, new, 1)

# Do not launch Vim after a failed installation. The upstream finally block
# unconditionally clears doInstallVim and invokes the callback, even when
# extraction or copying failed.
old = '''            public void run() {
                final int orientation = activity.getRequestedOrientation();
                fixOrientation(activity, orientationLock(activity));
                try {'''
new = '''            public void run() {
                final int orientation = activity.getRequestedOrientation();
                final boolean[] installSuccess = {false};
                final String[] installFailure = {"Unknown installation error"};
                fixOrientation(activity, orientationLock(activity));
                try {'''
if old not in s: raise SystemExit("Could not locate installer thread start")
s = s.replace(old, new, 1)

# Verify the files and executable paths that the launch scripts actually use
# before writing the completion marker.
old = '''                    id = activity.getResources().getIdentifier("version", "raw", activity.getPackageName());
                    copyScript(activity.getResources().openRawResource(id), versionPath + "/version");
                    new PrefValue(activity).setString(TermService.VERSION_NAME_KEY, TermService.APP_VERSION);
                } finally {'''
new = '''                    String[] requiredFiles = {
                        "bin/vim.default",
                        "bin/vim",
                        "bin/vim.app",
                        "bin/vim.app.default",
                        "bin/suvim",
                        "bin/vim.sh",
                        "vimrc",
                        "sysinit.vim",
                        "usr/etc/vimrc",
                        "usr/etc/src.vim.default",
                        "runtime/filetype.vim",
                        "runtime/doc/help.txt",
                        "runtime/doc/tags",
                        "runtime/syntax/synload.vim",
                        "runtime/pack/shiftrot/opt/termvim/plugin/ATE-termvim-vimrc.vim",
                        "usr/bin/busybox",
                        "usr/bin/bash",
                        "usr/bin/zip",
                        "usr/bin/unzip",
                        "usr/share/terminfo/x/xterm-256color"
                    };
                    for (String relativePath : requiredFiles) {
                        File required = new File(path, relativePath);
                        if (!required.isFile()) {
                            throw new IllegalStateException("Vim installation incomplete; missing " + required.getAbsolutePath());
                        }
                    }
                    String[] requiredDirectories = {"runtime/lang", "runtime/spell", "runtime/syntax", "runtime/doc", "runtime/tutor"};
                    for (String relativePath : requiredDirectories) {
                        if (!new File(path, relativePath).isDirectory()) {
                            throw new IllegalStateException("Vim runtime directory missing: " + new File(path, relativePath).getAbsolutePath());
                        }
                    }
                    String[] requiredExecutables = {"bin/vim.default", "bin/vim", "bin/vim.app", "bin/vim.app.default", "bin/suvim", "bin/vim.sh", "usr/bin/busybox", "usr/bin/bash", "usr/bin/zip", "usr/bin/unzip"};
                    for (String relativePath : requiredExecutables) {
                        File required = new File(path, relativePath);
                        if (!required.canExecute()) {
                            throw new IllegalStateException("Vim installation incomplete; not executable: " + required.getAbsolutePath());
                        }
                    }
                    id = activity.getResources().getIdentifier("version", "raw", activity.getPackageName());
                    if (id == 0 || copyScript(activity.getResources().openRawResource(id), versionPath + "/version") != 0
                            || !new File(versionPath, "version").isFile()) {
                        throw new IllegalStateException("Unable to write Vim installation version marker");
                    }
                    new PrefValue(activity).setString(TermService.VERSION_NAME_KEY, TermService.APP_VERSION);
                    installSuccess[0] = true;
                } catch (Exception e) {
                    installFailure[0] = e.getMessage() == null ? e.toString() : e.getMessage();
                    Log.e(TermDebug.LOG_TAG, "Vim installation failed", e);
                } finally {'''
if old not in s: raise SystemExit("Could not locate install completion marker")
s = s.replace(old, new, 1)

old = '''                            doInstallVim = false;
                            if (whenDone != null) whenDone.run();'''
new = '''                            if (installSuccess[0]) {
                                doInstallVim = false;
                                if (whenDone != null) whenDone.run();
                            } else {
                                doInstallVim = true;
                                new AlertDialog.Builder(activity)
                                    .setTitle("Vim installation failed")
                                    .setMessage(installFailure[0])
                                    .setPositiveButton(android.R.string.ok, null)
                                    .show();
                            }'''
if old not in s: raise SystemExit("Could not locate unconditional installer callback")
s = s.replace(old, new, 1)
old = '''            if (busybox(null)) {
                busybox("tar " + opt + " " + new File(in).getAbsolutePath() + " -C " + outDir);'''
new = '''            if (busybox(null) && !in.matches(".*\\\\.tar\\\\.xz$") && !in.endsWith(".so")) {
                busybox("tar " + opt + " " + new File(in).getAbsolutePath() + " -C " + outDir);'''
if old not in s:
    raise SystemExit("Could not locate BusyBox extraction branch in TermVimInstaller")
s = s.replace(old, new, 1)

# Tar archives contain both relative and absolute symlink targets. Resolve
# relative targets against the link's parent; do not prefix absolute targets
# with the parent directory (the upstream code corrupts those paths).
old = '''                        String target = file.getAbsoluteFile().getParent() + "/" + entry.getLinkName();
                        if (new File(target).exists()) {
                            file.delete();
                            Os.symlink(target, symlink);
                        }'''
new = '''                        File targetFile = new File(entry.getLinkName());
                        if (!targetFile.isAbsolute()) {
                            targetFile = new File(file.getAbsoluteFile().getParentFile(), entry.getLinkName());
                        }
                        file.delete();
                        Os.symlink(targetFile.getAbsolutePath(), symlink);'''
if old not in s: raise SystemExit("Could not locate tar symlink target handling")
s = s.replace(old, new, 1)

old = '''                    id = activity.getResources().getIdentifier("runtimetutor", "raw", activity.getPackageName());
                    installTar(runtimeDir, getInputStream(activity, id));

                    id = activity.getResources().getIdentifier("runtime_extra", "raw", activity.getPackageName());'''
new = '''                    id = activity.getResources().getIdentifier("runtimetutor", "raw", activity.getPackageName());
                    installTar(runtimeDir, getInputStream(activity, id));

                    String[] requiredRuntimeFiles = {
                        "runtime/filetype.vim",
                        "runtime/doc/help.txt",
                        "runtime/doc/tags",
                        "runtime/syntax/synload.vim"
                    };
                    for (String relativePath : requiredRuntimeFiles) {
                        if (!new File(path, relativePath).isFile()) {
                            throw new IllegalStateException("Vim runtime extraction failed; missing " + relativePath);
                        }
                    }
                    Log.i(TermDebug.LOG_TAG, "Verified Vim runtime files in " + path + "/runtime");

                    id = activity.getResources().getIdentifier("runtime_extra", "raw", activity.getPackageName());'''
if old not in s:
    raise SystemExit("Could not locate runtime extraction sequence in TermVimInstaller")
s = s.replace(old, new, 1)
installer.write_text(s)

# Python/Lua/Perl/Ruby/Tcl support is deliberately not included in this build.
python_stub = root / "term" / "src" / "vim" / "jniLibs" / "arm64-v8a" / "libsw.vim.python.so"
python_stub.unlink(missing_ok=True)
print("Prepared DroidVim: API 36, NDK r30, arm64-v8a only; optional scripting bridges removed.")
PY
