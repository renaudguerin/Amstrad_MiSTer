"""Inject the live Amstrad.sv save admission and RAM-map guards."""

from pathlib import Path
import re


root = Path(__file__).resolve().parents[1]
production = (root / "Amstrad.sv").read_text()
template = Path(__file__).with_name("b18_save_admission_test.sv").read_text()
for name in ("save_admit", "save_rampage_ok"):
    matches = re.findall(rf"(?m)^[ \t]*wire[ \t]+{name}[ \t]*=[ \t]*(.*?);", production, re.S)
    placeholder = f"wire {name} = 1'b0;"
    if len(matches) != 1 or template.count(placeholder) != 1:
        raise SystemExit(f"Expected exactly one guard and placeholder for {name}")
    template = template.replace(placeholder, f"wire {name} = {matches[0].strip()};")

output = root / "sim/obj_dir/b18_save_admission/b18_save_admission_test.sv"
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text(template)
