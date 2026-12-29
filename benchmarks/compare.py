#!/usr/bin/env python3
"""Defensible head-to-head scorecard comparing Swift baseline vs Blood rewrite."""
import json
import sys
from pathlib import Path


def fmt_us(v: float) -> str:
    if v >= 1000:
        return f"{v / 1000.0:.2f} ms"
    return f"{v:.1f} us"


def ratio_str(base: float, cand: float, lower_is_better: bool = True) -> str:
    if base == 0 or cand == 0:
        return "n/a"
    if lower_is_better:
        speedup = base / cand
        return f"{speedup:.2f}x faster" if speedup >= 1.0 else f"{1/speedup:.2f}x slower"
    speedup = cand / base
    return f"{speedup:.2f}x higher" if speedup >= 1.0 else f"{1/speedup:.2f}x lower"


def main():
    root = Path(__file__).parent / "results"
    swift_path = Path(sys.argv[1]) if len(sys.argv) > 1 else root / "swift_baseline.json"
    blood_path = Path(sys.argv[2]) if len(sys.argv) > 2 else root / "blood_result.json"

    swift = json.loads(swift_path.read_text())
    if not blood_path.exists():
        print("=== SWIFT BASELINE SUMMARY ===")
        env = swift["environment"]
        print(f"Machine: {env['cpu']} ({env['cores']} cores, {env['ram_bytes'] // (1<<30)} GiB RAM), macOS {env['macos_version']}")
        print(f"Toolchain: {env['toolchain']}")
        p = swift["parity"]
        print(f"Parity checks: {p['passed']} passed, {p['failed']} failed | 500-task digest={p['synthetic_500_digest']}")
        b = swift["build_and_size"]
        print(
            f"Build: clean={b['clean_build_s']}s, incr={b['incremental_build_s']}s, "
            f"unit={b['unit_test_s']}s | binary={b['app_binary_bytes'] / 1024:.1f} KiB, "
            f"bundle={b['app_bundle_bytes'] / 1024:.1f} KiB"
        )
        print("\n--- Deterministic Compute Microbenchmarks (p50 / p95 / p99) ---")
        for name, st in sorted(swift["microbenchmarks"].items()):
            print(f"  {name:28s} p50={fmt_us(st['p50_us']):>10s}  p95={fmt_us(st['p95_us']):>10s}  p99={fmt_us(st['p99_us']):>10s}  (chk={st['checksum']})")
        print("\n--- Live Amdahl's Law Breakdown (p50) ---")
        live = swift["live_breakdown"]
        obs = live["observed_counts"]
        print(f"  Observed: {obs['tasks_collected']}/{obs['tasks_visible']} tasks, {obs['links']} links, {obs['devices']} devices, {obs['nettop_processes']} nettop procs")
        for key in [
            "probe_systemStats",
            "probe_taskStats",
            "probe_linkStats",
            "probe_deviceStats",
            "reading_collect_total",
            "frame_on_live_reading",
            "traffic_nettop_snapshot",
        ]:
            st = live[key]
            print(f"  {key:28s} p50={fmt_us(st['p50_us']):>10s}  p95={fmt_us(st['p95_us']):>10s}")
        return

    blood = json.loads(blood_path.read_text())
    print("=== HEAD-TO-HEAD SCORECARD: SWIFT vs BLOOD ===\n")

    sp, bp = swift["parity"], blood["parity"]
    parity_ok = (
        sp["failed"] == 0
        and bp["failed"] == 0
        and sp["passed"] == bp["passed"]
        and sp["synthetic_500_digest"] == bp["synthetic_500_digest"]
    )
    print(f"[Gate 1: Parity] {'PASS' if parity_ok else 'FAIL'}  Swift={sp['passed']}/{sp['passed']+sp['failed']} (digest={sp['synthetic_500_digest']})  Blood={bp['passed']}/{bp['passed']+bp['failed']} (digest={bp['synthetic_500_digest']})\n")

    print("--- Deterministic Compute Microbenchmarks (p50) ---")
    print(f"{'Benchmark':28s} {'Swift p50':>11s} {'Blood p50':>11s} {'Delta':>15s} {'Swift p99':>11s} {'Blood p99':>11s} {'Chk':>5s} {'BldAllocs':>10s}")
    all_chk_match = True
    for name in sorted(swift["microbenchmarks"].keys()):
        s_st = swift["microbenchmarks"][name]
        b_st = blood["microbenchmarks"].get(name)
        if not b_st:
            continue
        chk_ok = str(s_st["checksum"]) == str(b_st["checksum"])
        if not chk_ok:
            all_chk_match = False
        al = b_st.get("allocs_per_iter", -1.0)
        al_str = f"{al:8.1f}" if al >= 0 else "     n/a"
        print(
            f"{name:28s} {fmt_us(s_st['p50_us']):>11s} {fmt_us(b_st['p50_us']):>11s} "
            f"{ratio_str(s_st['p50_us'], b_st['p50_us']):>15s} "
            f"{fmt_us(s_st['p99_us']):>11s} {fmt_us(b_st['p99_us']):>11s} "
            f"{'OK' if chk_ok else 'DIFF':>5s} {al_str:>10s}"
        )
    print(f"\n[Gate 1b: Microbenchmark Checksums] {'PASS (all identical)' if all_chk_match else 'DIFF DETECTED'}")

    print("\n--- Live Amdahl's Law Breakdown (p50) ---")
    sl, bl = swift["live_breakdown"], blood["live_breakdown"]
    print(f"{'Phase':28s} {'Swift p50':>11s} {'Blood p50':>11s} {'Delta':>15s}")
    for key in [
        "probe_systemStats",
        "probe_taskStats",
        "probe_linkStats",
        "probe_deviceStats",
        "reading_collect_total",
        "frame_on_live_reading",
        "traffic_nettop_snapshot",
    ]:
        sv = sl[key]["p50_us"]
        bv = bl[key]["p50_us"]
        print(f"{key:28s} {fmt_us(sv):>11s} {fmt_us(bv):>11s} {ratio_str(sv, bv):>15s}")

    sp_mib = swift.get("bench_process_phys_footprint_bytes", 0) / 1048576.0
    bp_mib = blood.get("bench_process_phys_footprint_bytes", 0) / 1048576.0
    print(f"\n--- Bench Process Physical Footprint ---")
    print(f"  Swift: {sp_mib:.2f} MiB  |  Blood: {bp_mib:.2f} MiB  ({ratio_str(sp_mib, bp_mib)})")

    print("\n--- Build & Binary Size (Full GUI App: Lilt.app vs LiltBlood.app) ---")
    sb, bb = swift["build_and_size"], blood["build_and_size"]
    for key, label, unit in [
        ("clean_build_s", "Clean build", "s"),
        ("incremental_build_s", "Incremental build", "s"),
        ("unit_test_s", "Test cycle", "s"),
        ("app_binary_bytes", "GUI binary size", "KiB"),
        ("app_bundle_bytes", "App bundle size", "KiB"),
    ]:
        sv = sb.get(key, 0)
        bv = bb.get(key, 0)
        if unit == "KiB":
            print(f"  {label:22s} Swift={sv/1024:8.1f} KiB  Blood={bv/1024:8.1f} KiB  ({ratio_str(sv, bv)})")
        else:
            print(f"  {label:22s} Swift={sv:8.3f} s    Blood={bv:8.3f} s    ({ratio_str(sv, bv)})")
    if "core_binary_bytes" in bb:
        print(f"  {'Core-only binary':22s} Blood={bb['core_binary_bytes']/1024:8.1f} KiB")

    if "ui_benchmarks" in blood:
        print("\n--- Blood Headless UI Frame Render (422x616 panel, 31 samples) ---")
        for mode, st in sorted(blood["ui_benchmarks"].items()):
            fp = st.get("phys_footprint_bytes", 0) / 1048576.0
            print(
                f"  {mode:28s} p50={fmt_us(st['p50_us']):>9s}  p95={fmt_us(st['p95_us']):>9s}  "
                f"p99={fmt_us(st['p99_us']):>9s}  allocs/frame={st['allocs_per_frame']:.1f}  "
                f"footprint={fp:.2f} MiB"
            )


if __name__ == "__main__":
    main()
