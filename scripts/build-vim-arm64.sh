#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd "${1:-droidvim}" && pwd)"
: "${ANDROID_HOME:?ANDROID_HOME is not set; run android-actions/setup-android first}"
NDK_VERSION="30.0.16248370"
API="21"
TRIPLE="aarch64-linux-android"
TOOLCHAIN="$ANDROID_HOME/ndk/$NDK_VERSION/toolchains/llvm/prebuilt/linux-x86_64/bin"
WORK_DIR="${RUNNER_TEMP:-/tmp}/droidvim-vim-build"
NC_PREFIX="$WORK_DIR/ncurses-prefix"
VIM_SRC="$WORK_DIR/vim"
OUT="$APP_DIR/term/src/vim/jniLibs/arm64-v8a"
RAW="$APP_DIR/term/src/vim/res/raw"
JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"

mkdir -p "$WORK_DIR" "$NC_PREFIX" "$OUT" "$RAW"

# Keep the native build tree between CI runs. Refresh the shallow checkout
# without throwing away configured objects and generated build files.
if [ -d "$VIM_SRC/.git" ]; then
  git -C "$VIM_SRC" fetch --depth=1 origin master
  git -C "$VIM_SRC" reset --hard FETCH_HEAD
else
  git clone --depth=1 https://github.com/vim/vim.git "$VIM_SRC"
fi
VIM_SHA="$(git -C "$VIM_SRC" rev-parse --short=12 HEAD)"
echo "VIM_SHA=$VIM_SHA" >> "${GITHUB_ENV:-/dev/null}"

export CC="$TOOLCHAIN/$TRIPLE$API-clang"
export CXX="$TOOLCHAIN/$TRIPLE$API-clang++"
export AR="$TOOLCHAIN/llvm-ar"
export AS="$CC"
export RANLIB="$TOOLCHAIN/llvm-ranlib"
export STRIP="$TOOLCHAIN/llvm-strip"
export NM="$TOOLCHAIN/llvm-nm"
export PATH="$TOOLCHAIN:$PATH"
export PKG_CONFIG=""
export CFLAGS="-Os -fPIC -fPIE"
export CPPFLAGS=""
export LDFLAGS="-Wl,-z,max-page-size=16384"

# Build only the terminal library Vim needs. No optional scripting runtimes.
NCURSES_TARBALL="$WORK_DIR/ncurses-6.6.tar.gz"
if [ ! -f "$NC_PREFIX/lib/libncursesw.so" ] && [ ! -f "$NC_PREFIX/lib/libncursesw.so.6" ]; then
  if [ ! -f "$NCURSES_TARBALL" ]; then
    curl -fsSL "https://ftp.gnu.org/gnu/ncurses/ncurses-6.6.tar.gz" -o "$NCURSES_TARBALL"
  fi
  if [ ! -d "$WORK_DIR/ncurses-6.6" ]; then
    tar -xzf "$NCURSES_TARBALL" -C "$WORK_DIR"
  fi
  cd "$WORK_DIR/ncurses-6.6"
  ./configure \
    --host="$TRIPLE" \
    --prefix="$NC_PREFIX" \
    --enable-widec \
    --disable-nls \
    --disable-stripping \
    --without-manpages
  make -j"$JOBS"
  make install
fi

# Build Vim as an Android PIE executable stored under the JNI .so name used
# by DroidVim's installer. Page-size alignment is explicit for 16 KiB devices.
cd "$VIM_SRC"
export CFLAGS="-Os -fPIC -fPIE -I$NC_PREFIX/include"
export CPPFLAGS="-I$NC_PREFIX/include"
export LDFLAGS="-s -pie -L$NC_PREFIX/lib -Wl,-z,max-page-size=16384"
./configure \
  --build=x86_64-pc-linux-gnu \
  --host="$TRIPLE" \
  --prefix=/usr \
  --with-features=huge \
  --enable-multibyte \
  --enable-terminal \
  --enable-gui=no \
  --without-x \
  --with-tlib=ncursesw \
  --with-compiledby="zettelmuseum" \
  --disable-nls \
  --disable-netbeans \
  --disable-pythoninterp \
  --disable-python3interp \
  --disable-luainterp \
  --disable-perlinterp \
  --disable-rubyinterp \
  --disable-tclinterp \
  ac_cv_sizeof_int=4 \
  vim_cv_getcwd_broken=no \
  vim_cv_memmove_handles_overlap=yes \
  vim_cv_stat_ignores_slash=yes \
  vim_cv_tgetent=zero \
  vim_cv_terminfo=yes \
  vim_cv_toupper_broken=no \
  vim_cv_tty_group=world

make -j"$JOBS"
test -x "$VIM_SRC/src/vim"
mkdir -p "$OUT"
cp "$VIM_SRC/src/vim" "$OUT/libvim.default.so"

# xxd is a separate small command-line utility distributed with Vim.
make -C "$VIM_SRC/src/xxd" \
  CC="$CC" \
  CFLAGS="-Os -fPIC -fPIE" \
  LDFLAGS="-pie -Wl,-z,max-page-size=16384"
test -x "$VIM_SRC/src/xxd/xxd"
cp "$VIM_SRC/src/xxd/xxd" "$OUT/libxxd.so"

# Vim's ncursesw shared library is loaded via the app's LD_LIBRARY_PATH.
# Preserve the SONAME file name expected by the dynamic linker.
for lib in "$NC_PREFIX"/lib/libncursesw.so* "$NC_PREFIX"/lib/libtinfow.so*; do
  [ -e "$lib" ] || continue
  cp -L "$lib" "$OUT/$(basename "$lib")"
done

# Refresh runtime files from the exact Vim source revision used above.
# TermVimInstaller extracts every runtime archive into APPFILES, while
# VIMRUNTIME is APPFILES/runtime. Therefore each archive MUST retain its
# leading "runtime/" path component.
tar -C "$VIM_SRC" \
  --exclude='runtime/doc' --exclude='runtime/lang' --exclude='runtime/spell' \
  --exclude='runtime/syntax' --exclude='runtime/tutor' \
  -cJf "$RAW/runtime" runtime
for item in "lang:runtimelang" "spell:runtimespell" "syntax:runtimesyntax" "doc:runtimedoc" "tutor:runtimetutor"; do
  dir="${item%%:*}"
  name="${item#*:}"
  if [ -d "$VIM_SRC/runtime/$dir" ]; then
    tar -C "$VIM_SRC" -cJf "$RAW/$name" "runtime/$dir"
  else
    tar -C "$WORK_DIR" -cJf "$RAW/$name" --files-from /dev/null
  fi
done

# Fail the build if help/runtime archives lose the directory prefix expected
# by TermVimInstaller, or if the mandatory help entry points are absent.
# Avoid piping tar into grep -q: grep may exit early and make tar fail
# with EPIPE under the workflow's pipefail setting.
tar -tJf "$RAW/runtimedoc" > "$WORK_DIR/runtimedoc.list"
tar -tJf "$RAW/runtime" > "$WORK_DIR/runtime.list"
tar -tJf "$RAW/runtimesyntax" > "$WORK_DIR/runtimesyntax.list"
tar -tJf "$RAW/runtimelang" > "$WORK_DIR/runtimelang.list"
tar -tJf "$RAW/runtimespell" > "$WORK_DIR/runtimespell.list"
tar -tJf "$RAW/runtimetutor" > "$WORK_DIR/runtimetutor.list"
grep -Fxq 'runtime/filetype.vim' "$WORK_DIR/runtime.list"
grep -Fxq 'runtime/doc/help.txt' "$WORK_DIR/runtimedoc.list"
grep -Fxq 'runtime/doc/tags' "$WORK_DIR/runtimedoc.list"
grep -Fxq 'runtime/syntax/synload.vim' "$WORK_DIR/runtimesyntax.list"
grep -q '^runtime/lang/' "$WORK_DIR/runtimelang.list"
grep -q '^runtime/spell/' "$WORK_DIR/runtimespell.list"
grep -q '^runtime/tutor/' "$WORK_DIR/runtimetutor.list"
grep -q '^runtime/' "$WORK_DIR/runtime.list"

# Check the static extra ZIPs against the exact destinations used by the
# Android installer (all are extracted into APPFILES, never into runtime/).
unzip -Z1 "$APP_DIR/term/src/vim/res/raw/runtime_extra.zip" > "$WORK_DIR/runtime-extra.list"
unzip -Z1 "$APP_DIR/term/src/vim/res/raw/shell_vim.zip" > "$WORK_DIR/shell-vim.list"
grep -Fxq 'vimrc' "$WORK_DIR/runtime-extra.list"
grep -Fxq 'sysinit.vim' "$WORK_DIR/runtime-extra.list"
grep -Fxq 'runtime/pack/shiftrot/opt/termvim/plugin/ATE-termvim-vimrc.vim' "$WORK_DIR/runtime-extra.list"
grep -Fxq 'usr/etc/vimrc' "$WORK_DIR/shell-vim.list"
grep -Fxq 'usr/etc/src.vim.default' "$WORK_DIR/shell-vim.list"
printf 'Vim source %s\\n' "$VIM_SHA" > "$RAW/version"

# These resources are loaded by name through Resources.getIdentifier().
# Keep them explicitly so R8 resource shrinking cannot remove the runtime.
cat > "$RAW/keep.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources xmlns:tools="http://schemas.android.com/tools"
    tools:keep="@raw/runtime,@raw/runtimedoc,@raw/runtimelang,@raw/runtimespell,@raw/runtimesyntax,@raw/runtimetutor,@raw/version" />
EOF

# Ensure optional Vim interpreters are absent from this APK.
rm -f "$OUT/libsw.vim.python.so"

echo "Built arm64 Vim from $VIM_SHA"
"$TOOLCHAIN/llvm-readelf" -h "$OUT/libvim.default.so" | grep -E 'Class:|Machine:'
"$TOOLCHAIN/llvm-readelf" -l "$OUT/libvim.default.so" | grep LOAD
"$TOOLCHAIN/llvm-readelf" -d "$OUT/libvim.default.so" | grep NEEDED || true
