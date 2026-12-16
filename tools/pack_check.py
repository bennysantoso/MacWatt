"""Short, opt-in battery load experiment. Run from project root on battery."""
import re
import subprocess
import time


def sample():
    data = subprocess.check_output(["./macwatt", "--discover", "1", "100"], text=True)
    values = {k: float(v) for k, v in re.findall(
        r"^  (B0AV|B0AC|B0AP|PDTR): (-?[\d.]+) ", data, re.M)}
    if len(values) < 4 or values["PDTR"] > 0.1 or values["B0AC"] >= 0:
        raise SystemExit("Requires valid battery discharge samples")
    mv, ma = values["B0AV"], values["B0AC"]
    if abs(mv * ma / 1000 - values["B0AP"]) > 150:
        return None
    return mv, ma


def main():
    for _ in range(3):
        time.sleep(2)
        before = sample()
        end = time.monotonic() + 2
        while time.monotonic() < end:
            pass
        after = sample()
        if before and after:
            dv, di = (a - b for a, b in zip(before, after))
            if di >= 300 and dv > 0:
                print("Pack change", dv, "mV", di, "mA. Apparent", round(1000*dv/di, 1), "mOhm")
                continue
        print("Inconclusive transition")


if __name__ == "__main__":
    main()
