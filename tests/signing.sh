#!/bin/sh
set -eu
root=$(mktemp -d "$PWD/.probe.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
export HOME="$root"
export LC_ALL=C
codesign --verify --strict --deep OrdinX.app
expect_failure(){
    reason=$1; shift
    if "$@" >"$root/log" 2>&1; then echo 'unexpected success'; exit 1; fi
    cat "$root/log"
    grep -Fq "$reason" "$root/log" || { echo 'wrong rejection reason'; exit 1; }
}
expect_failure '证书指纹格式错误' sh desktop/release setup not-a-fingerprint
mkdir -p "$HOME/Library/Application Support/OrdinX-Public-Signing"
printf '%s\n' 0000000000000000000000000000000000000000 local.ordinx.public > "$HOME/Library/Application Support/OrdinX-Public-Signing/identity"
expect_failure '未找到选定的有效代码签名身份' sh desktop/build --release
expect_failure 'code failed to satisfy specified code requirement' sh desktop/release check OrdinX.app
python3 - "$root" <<'PY'
import sys,pathlib
s=pathlib.Path('desktop/Computer.swift').read_text().split('enum ComputerAccess')[0]
pathlib.Path(sys.argv[1],'probe.swift').write_text(s+'''
let file=CommandLine.arguments[1]
precondition(FileReadCheck.test(file).contains("不存在"))
try Data().write(to:URL(fileURLWithPath:file))
precondition(FileReadCheck.test(file).contains("为空"))
try Data([42]).write(to:URL(fileURLWithPath:file))
precondition(FileReadCheck.test(file).contains("可读"))
precondition(FileReadCheck.test("/").contains("普通文件"))
precondition(FileReadCheck.test("relative").contains("绝对路径"))
print("read probe passed")
''')
PY
swift "$root/probe.swift" "$root/data"
