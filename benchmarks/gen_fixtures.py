#!/usr/bin/env python3
"""Generate deterministic benchmark fixtures for Lilt (Swift vs Blood)."""
from pathlib import Path

OUT = Path(__file__).parent / "fixtures"
OUT.mkdir(parents=True, exist_ok=True)


def gen_nettop_csv(rows: int = 500) -> str:
    lines = ["time,,bytes_in,bytes_out,"]
    # Deterministic LCG so both languages parse the exact same corpus.
    state = 0x12345678
    names = [
        "Safari",
        "Google Chrome Helper (Renderer)",
        "Worker, beta",
        "com.apple.WebKit.Networking",
        "\"Quoted, App\"",
        "Slack Helper",
        "cargo",
        "git-remote-https",
        "mDNSResponder",
        "ControlCenter",
    ]
    for i in range(rows):
        state = (1664525 * state + 1013904223) & 0xFFFFFFFF
        if i % 37 == 13:
            lines.append("malformed.row,not_a_num,also_bad,")
            continue
        if i % 53 == 7:
            lines.append("09:00:02,zero_pid.0,100,200,")
            continue
        name = names[i % len(names)]
        pid = 100 + i
        rx = (state % 50_000_000) + i * 1024
        state = (1664525 * state + 1013904223) & 0xFFFFFFFF
        tx = (state % 10_000_000) + i * 512
        lines.append(f"09:00:02,{name}.{pid},{rx},{tx},")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    csv_text = gen_nettop_csv(500)
    (OUT / "nettop_500.csv").write_text(csv_text, encoding="utf-8")
    print(f"Wrote {OUT / 'nettop_500.csv'} ({len(csv_text)} bytes)")
