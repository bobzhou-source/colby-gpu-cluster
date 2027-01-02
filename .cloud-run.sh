swift build --build-system native -c release --product ColbyGPUCluster --scratch-path /tmp/b > /tmp/log.txt 2>&1 || { grep error: /tmp/log.txt | sort -u | tee $OUT/errors.txt | head -30; exit 1; }
cd /tmp/b/release; mkdir -p /tmp/o/release; cp -R ColbyGPUCluster *.bundle /tmp/o/release/; tar czf $OUT/app.tgz -C /tmp/o .
one() { ./ColbyGPUCluster --render-god $OUT/w$1 --seed $1 --villages 4 --years 50 --audit $OUT/w$1.json --view whole --city-size 900x600 --city-scale 1 > $OUT/w$1.log 2>&1; echo "$1 ended $?" >> $OUT/w$1.log; }
for s in 88 99 111 122 133 144 155 166; do while [ $(jobs -rp | wc -l) -ge $(sysctl -n hw.ncpu) ]; do sleep 3; done; one $s & done; wait; exit 0
