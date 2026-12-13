// Run in the Web Inspector console in a foreground tab. Returns a Promise with
// callback timing, not physical display FPS. The original scroll position is restored.
(async () => {
    const origin = { left: scrollX, top: scrollY, behavior: "instant" };
    const root = document.scrollingElement;
    if (!root || root.scrollHeight - innerHeight < 500) throw Error("No scrollable workload");
    const results = [];
    try {
        for (let run = 1; run <= 5; run++) {
            scrollTo(0, 0);
            await new Promise(resolve => setTimeout(resolve, 400));
            const intervals = [], seconds = Array(15).fill(0);
            let distance = 0, direction = 1, hidden = document.hidden;
            const start = performance.now();
            let last = start;
            await new Promise(resolve => {
                function tick() {
                    const now = performance.now(), elapsed = now - start, dt = now - last;
                    hidden ||= document.hidden;
                    if (elapsed >= 15000) return resolve();
                    intervals.push(dt);
                    seconds[Math.floor(elapsed / 1000)]++;
                    const speed = elapsed < 3000 ? 0.45 : elapsed < 6000 ? 3 :
                        elapsed < 9000 ? 4 * Math.exp(-(elapsed - 6000) / 950) : 2;
                    if (elapsed >= 9000 && Math.floor((last - start) / 500) !== Math.floor(elapsed / 500)) {
                        direction *= -1;
                    }
                    const y = scrollY;
                    if (y <= 1) direction = 1;
                    if (y + innerHeight >= root.scrollHeight - 2) direction = -1;
                    scrollBy({ top: direction * speed * Math.min(50, dt), behavior: "instant" });
                    distance += Math.abs(scrollY - y);
                    last = now;
                    requestAnimationFrame(tick);
                }
                requestAnimationFrame(tick);
            });
            const ordered = [...intervals].sort((a, b) => a - b);
            const percentile = q => ordered[Math.ceil(q * ordered.length) - 1];
            results.push({
                run, valid: !hidden && distance > 0, distance, width: innerWidth, height: innerHeight,
                callbacksPerSecond: intervals.length / 15, minimum: Math.min(...seconds),
                below60Percent: seconds.filter(n => n < 60).length * 100 / 15,
                p95: percentile(0.95), p99: percentile(0.99), worst: percentile(1),
                over33: intervals.filter(dt => dt > 33).length, unsampledTail: 15000 - (last - start)
            });
        }
    } finally {
        scrollTo(origin);
    }
    console.table(results);
    return results;
})();
