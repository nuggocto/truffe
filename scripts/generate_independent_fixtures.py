"""Generate TS 38.211 reference vectors and PSS-only captures without Truffe."""

import argparse
import cmath
import json
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "fixtures"
SOURCE = (
    "3GPP TS 38.211 Release 17 v17.11.0 sections 7.4.2.2 and 7.4.2.3. "
    "Cross-checked against OCUDU 4baf4260014636f2b4adcca7eb0657cd890c0bd6 "
    "(BSD-3-Clause-Open-MPI)."
)
# OCUDU generator outputs at unit amplitude, first sign in bit 126, negative = 1.
PSS_SIGNS = [
    0x379CACC1B5D191024D3DC3F8EC52FAA1,
    0x0C881269EE1FC76297D50B79CACC1B5D,
    0x7E3B14BEA85BCE5660DAE8C881269EE1,
]
SSS_SIGNS = {
    0: 0x0010454C75018BFD216D79E7C5062277,
    127: 0x7814E03B1DBC5142785334C8030CFD49,
    1007: 0x5E4B7E2B51F2DD5A45AB41B7912F4420,
}


def m_sequence(register, tap):
    signs = []
    for _ in range(127):
        signs.append(-1 if register & 1 else 1)
        feedback = (register ^ (register >> tap)) & 1
        register = (register >> 1) | (feedback << 6)
    return signs


def rotate(seq, offset):
    return seq[offset:] + seq[:offset]


def cross_check(signs, reference):
    if signs != [-1 if bit == "1" else 1 for bit in f"{reference:0127b}"]:
        raise ValueError(f"sequence disagrees with OCUDU {reference:032x}")
    return signs


def sequences():
    base = m_sequence(0b1110110, 4)
    pss = [cross_check(rotate(base, 43 * i), ref) for i, ref in enumerate(PSS_SIGNS)]
    sss = []
    for pci, reference in SSS_SIGNS.items():
        group, identity = divmod(pci, 3)
        a = rotate(m_sequence(1, 4), 15 * (group // 112) + 5 * identity)
        b = rotate(m_sequence(1, 1), group % 112)
        signs = cross_check([x * y for x, y in zip(a, b)], reference)
        sss.append({"pci": pci, "signs": signs})
    return {"source": SOURCE, "pss": pss, "sss": sss}


def waveform(signs, start, gain, count):
    # Sections 7.4.3.1 and 5.3.1. Sum only occupied carriers at signed frequencies.
    roots = [cmath.exp(2j * cmath.pi * k / 512) for k in range(512)]
    symbol = []
    for t in range(512):
        value = sum(d * roots[(k - 120) * t % 512] for k, d in enumerate(signs, 56))
        symbol.append(gain * value / 512)
    data = bytearray(count * 8)
    for i, sample in enumerate(symbol[-36:] + symbol, start - 36):
        struct.pack_into("<ff", data, 8 * i, sample.real, sample.imag)
    return bytes(data)


def json_bytes(value):
    return (json.dumps(value, indent=2) + "\n").encode()


def fixtures():
    vectors = sequences()
    yield ROOT / "reference/sync_vectors.json", json_bytes(vectors)
    for identity, start, gain, count in [
        (0, 36, -0.75j, 548),
        (1, 4096, 0.5 + 0.25j, 8192),
        (2, 719, -0.375 + 0.625j, 1536),
    ]:
        directory = ROOT / "independent" / f"nid2_{identity}_idx{start}"
        capture = {
            "schema_version": 1,
            "profile": "fr1-15khz-7p68msps-case-a",
            "sample_format": "cf32_le",
            "sample_rate_hz": 7680000,
            "sample_count": count,
            "iq_file": "samples.cf32",
        }
        truth = {
            "schema_version": 1,
            "sample_count": count,
            "expected": {"sample_index": start, "n_id_2": identity},
        }
        yield directory / "capture.json", json_bytes(capture)
        yield directory / "truth.json", json_bytes(truth)
        yield directory / capture["iq_file"], waveform(vectors["pss"][identity], start, gain, count)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="compare without writing")
    args = parser.parse_args()
    for path, data in fixtures():
        if args.check:
            if not path.is_file() or path.read_bytes() != data:
                raise SystemExit(f"missing or stale fixture: {path}")
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
    print("Verified 3 PSS and 3 SSS vectors against OCUDU signs and 3 independent captures.")


if __name__ == "__main__":
    main()
