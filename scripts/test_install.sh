#!/bin/sh
# Tries install.sh with releases that are made up here: only curl is replaced.
set -eu
cd "$(dirname "$0")/.." || exit
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin" "$work/web"

# It answers from web/ and, as GitHub does, leads from latest to a page.
cat >"$work/bin/curl" <<'END'
#!/bin/sh
out= url=
while [ $# -gt 0 ]; do
	case $1 in
	-o) out=$2; shift ;;
	-w | --proto | --retry) shift ;;
	https://*) url=$1 ;;
	esac
	shift
done
case $url in
*/releases/latest) cat "$WEB/latest" ;;
*/releases/download/*) cp "$WEB/${url##*/download/}" "$out" 2>/dev/null || exit 22 ;;
*) exit 6 ;;
esac
END
chmod +x "$work/bin/curl"

release() { # version, what the program says it is
	name=tzt-$1-macos-arm64
	mkdir -p "$work/web/$1" "$work/$name"
	printf '#!/bin/sh\necho "tzt %s"\n' "$2" >"$work/$name/tzt"
	chmod +x "$work/$name/tzt"
	tar -czf "$work/web/$1/$name.tar.gz" -C "$work" "$name"
	(cd "$work/web/$1" && shasum -a 256 "$name.tar.gz" >SHA256SUMS.txt)
}
latest() { printf 'https://github.com/dwlhm/tzt/releases%s' "$1" >"$work/web/latest"; }

failed=0
# expect <what> <exit code> <part of what it says> <version that is there after> [argument]
expect() {
	what=$1 code=$2 part=$3 after=$4
	shift 4
	got=0
	said=$(env WEB="$work/web" HOME="$work/home" TZT_DIR="$dir" PATH="$work/bin:/usr/bin:/bin:/usr/sbin:/sbin" sh install.sh "$@" 2>&1) || got=$?
	is=none
	[ ! -x "$dir/tzt" ] || is=$("$dir/tzt")
	left=$(find "$dir" -name '.tzt-new.*' 2>/dev/null) || true # no directory yet
	case $said in *"$part"*) told=yes ;; *) told=no ;; esac
	if [ "$got" = "$code" ] && [ $told = yes ] && [ "$is" = "$after" ] && [ -z "$left" ]; then
		echo "ok    $what"
	else
		failed=1
		echo "FAIL  $what: exit $got, there is $is, it said:"
		echo "$said"
	fi
}

dir="$work/a place/bin"
latest ''
expect "no release yet" 1 "no release yet" none
release v0.1.0 v0.1.0
latest /tag/v0.1.0
expect "the first time" 0 "does not look there yet" "tzt v0.1.0"
expect "nothing new" 0 "already in" "tzt v0.1.0"
release v0.2.0 v0.2.0
latest /tag/v0.2.0
expect "an update" 0 "it was tzt v0.1.0" "tzt v0.2.0"
expect "back to a named version" 0 "it was tzt v0.2.0" "tzt v0.1.0" v0.1.0
expect "one that is not there" 1 "cannot be downloaded" "tzt v0.1.0" v9.0.0
expect "no version" 1 "is no version" "tzt v0.1.0" ../../x
release v0.3.0 v0.3.0
echo more >>"$work/web/v0.3.0/tzt-v0.3.0-macos-arm64.tar.gz"
expect "a damaged download" 1 "damaged" "tzt v0.1.0" v0.3.0
release v0.4.0 v0.4.0
: >"$work/web/v0.4.0/SHA256SUMS.txt"
expect "no checksum" 1 "damaged" "tzt v0.1.0" v0.4.0
release v0.5.0 other
expect "a program that is another one" 1 "does not run here" "tzt v0.1.0" v0.5.0
chmod 555 "$dir"
expect "a directory that is not ours" 1 "cannot be written to" "tzt v0.1.0" v0.2.0
chmod 755 "$dir"
dir="$work/home/.local/bin"
printf '#!/bin/sh\n' >"$work/bin/tzt"
chmod +x "$work/bin/tzt"
expect "another tzt that comes first" 0 "runs another one first" "tzt v0.2.0"
exit $failed
