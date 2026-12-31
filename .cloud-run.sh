set +x
P=$(xcrun --show-sdk-platform-path)/Developer; F="-swift-version 6 -enable-testing -parse-as-library -wmo -O -g -num-threads 4"; M=/tmp/m; mkdir -p $M /tmp/o /tmp/strip; I="-I $M"; O=
for m in VoxelEngine WorldSim GodWorld GodPanel; do xcrun swiftc $F $I -module-name $m -emit-module -emit-module-path $M/$m.swiftmodule -emit-library -static -o $M/lib$m.a Sources/$m/*.swift > /tmp/log.txt 2>&1 || { grep error: /tmp/log.txt | sort -u | tee $OUT/errors.txt | head -30; exit 1; }; O="$M/lib$m.a $O"; echo "$m $SECONDS s"; done
for t in GodWorldTests WorldSimTests; do T=/tmp/$t.xctest; mkdir -p $T/Contents/MacOS; xcrun swiftc $F $I -F $P/Library/Frameworks -I $P/usr/lib -L $P/usr/lib -framework XCTest -Xlinker -rpath -Xlinker $P/Library/Frameworks -Xlinker -rpath -Xlinker $P/usr/lib -module-name $t -emit-library -Xlinker -bundle -o $T/Contents/MacOS/$t Tests/$t/*.swift $O > /tmp/log.txt 2>&1 || { grep -E "error:|Undefined|ld:" /tmp/log.txt | sort -u | tee $OUT/errors-$t.txt | head -30; continue; }; done
echo "tests built $SECONDS s"; export CGC_STRIP=/tmp/strip
cat > /tmp/one.sh <<'K'
# one MODULE.CLASS/TEST, stopped and sampled when it takes too long
T=/tmp/${1%%.*}.xctest; L=$OUT/${1//\//_}.log; most=300; case $1 in *Whole*) most=1500;; *WarmStepWithBothSides*) most=900;; esac
$(xcrun -f xctest) -XCTest $1 $T > $L 2>&1 & p=$!; n=0
while kill -0 $p 2>/dev/null; do sleep 1; n=$((n+1)); if [ $n -ge $most ]; then echo "TOO LONG after $n s" >> $L; sample $p 3 -mayDie 2>/dev/null | head -90 >> $L; kill -9 $p; fi; done
wait $p; c=$?; echo "PID $p EXIT $c SECONDS $n" >> $L
K
ls /tmp/*.xctest -d; want="PanelTests HandTests FamiliesTests PanelPictures"
for t in GodWorldTests WorldSimTests; do [ -x /tmp/$t.xctest/Contents/MacOS/$t ] || continue; for f in Tests/$t/*.swift; do perl -ne 'if (/^\s*(?:\@MainActor )?(?:final )?class (\w+): XCTestCase/) { $c = $1 } while (/func (test\w+)\(/g) { print "'$t'.$c/$1\n" if $c }' $f; done; done > /tmp/all.txt
[ -n "$want" ] && grep -E "$(echo $want | tr ' ' '|')" /tmp/all.txt > /tmp/some.txt || cp /tmp/all.txt /tmp/some.txt; wc -l < /tmp/some.txt
xargs -P 3 -n 1 bash /tmp/one.sh < /tmp/some.txt; echo "tests done $SECONDS s"; sleep 15
cat > /tmp/crash.py <<'K'
import glob, json, os, subprocess, re
out = os.environ["OUT"]; pids = {}
for f in glob.glob(out + "/*.log"):
    m = re.search(r"PID (\d+) EXIT", open(f, errors="replace").read()); 
    if m: pids[int(m[1])] = f
for t in ("GodWorldTests", "WorldSimTests"):
    if os.path.exists(f"/tmp/{t}.xctest"): subprocess.run(["dsymutil", f"/tmp/{t}.xctest/Contents/MacOS/{t}", "-o", f"/tmp/{t}.dSYM"], capture_output=True)
for f in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/*.ips")):
    try: j = json.loads(open(f).read().split("\n", 1)[1])
    except Exception: continue
    log = pids.get(j.get("pid")); 
    if not log: continue
    images = j["usedImages"]; th = j["threads"][j.get("faultingThread", 0)]; lines = [f"CRASH {j.get('exception', {}).get('type')} {j.get('asi')}"]
    for fr in th["frames"][:28]:
        im = images[fr["imageIndex"]]; name = im.get("name", "?")
        if name in ("GodWorldTests", "WorldSimTests"):
            a = subprocess.run(["atos", "-i", "-arch", "arm64", "-o", f"/tmp/{name}.dSYM/Contents/Resources/DWARF/{name}", hex(fr["imageOffset"])], capture_output=True, text=True).stdout.strip(); lines += ["  " + x for x in a.split("\n")[:6]]
        else: lines.append(f"  {name} {fr.get('symbol', '')}")
    open(log, "a").write("\n".join(lines) + "\n")
K
python3 /tmp/crash.py; echo ok > /tmp/o/ok; tar czf $OUT/app.tgz -C /tmp/o .; tar czf $OUT/strips.tgz -C /tmp strip; exit 0
