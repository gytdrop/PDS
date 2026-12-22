#!/usr/bin/env python3
"""Validate SDF models, inertia tensors, geometry clearances, and PX4 airframe parity."""

from __future__ import annotations

import glob
import math
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parent.parent
PARTS_LIB = ROOT / "Parts_library"
AIRFRAME_FILE = ROOT / "airframes" / "4025_gz_modular_drone"


def check_sdfs() -> float:
    sdfs = sorted(PARTS_LIB.rglob("*.sdf"))
    assert len(sdfs) >= 5, f"Expected >= 5 SDF files under {PARTS_LIB}, found {sdfs}"

    for path in sdfs:
        root = ET.parse(path).getroot()
        for link in root.findall(".//link"):
            name = link.get("name", "<unnamed>")
            inert = link.find("inertial/inertia")
            if inert is not None:
                ixx = float(inert.findtext("ixx"))
                iyy = float(inert.findtext("iyy"))
                izz = float(inert.findtext("izz"))
                assert ixx > 0 and iyy > 0 and izz > 0, (
                    f"Non-positive inertia in {path.relative_to(ROOT)}:{name}"
                )
                assert (
                    ixx + iyy >= izz and ixx + izz >= iyy and iyy + izz >= ixx
                ), f"Triangle inequality failed in {path.relative_to(ROOT)}:{name}"
                if name == "rotor":
                    assert abs(ixx - iyy) < 1e-9, (
                        f"Asymmetric rotor inertia in {path.relative_to(ROOT)}"
                    )
            mass_el = link.find("inertial/mass")
            if mass_el is not None and path.name == "model.sdf":
                assert float(mass_el.text) > 0, (
                    f"Non-positive mass in {path.relative_to(ROOT)}:{name}"
                )
        print(f"OK  XML + inertia: {path.relative_to(ROOT)}")

    # Compute AUW from actual <include> entries in modular_drone/model.sdf
    md = ET.parse(PARTS_LIB / "modular_drone" / "model.sdf").getroot()
    total_mass = 0.0
    for inc in md.findall(".//include"):
        uri = (inc.findtext("uri") or "").replace("model://", "").strip("/")
        sub_sdf = PARTS_LIB / uri / "model.sdf"
        assert sub_sdf.is_file(), f"Included model not found: {uri}"
        sub_root = ET.parse(sub_sdf).getroot()
        total_mass += sum(float(el.text) for el in sub_root.findall(".//link/inertial/mass"))
    return total_mass


def check_chassis_geometry() -> None:
    ch = ET.parse(PARTS_LIB / "chassis" / "model.sdf").getroot()
    arm_len = float(
        ch.find(".//visual[@name='arm_fl_visual']/geometry/box/size").text.split()[0]
    )
    arm_tip = 0.075 + (arm_len / 2.0) * math.cos(math.radians(45))
    assert arm_tip >= 0.15, f"Arm tip {arm_tip:.4f} m does not reach motor at 0.15 m"

    bat_z = float(ch.find(".//collision[@name='battery_collision']/pose").text.split()[2])
    bat_h = float(
        ch.find(".//collision[@name='battery_collision']/geometry/box/size").text.split()[2]
    )
    skid_z = float(ch.find(".//collision[@name='skid_fl_collision']/pose").text.split()[2])
    skid_r = float(
        ch.find(".//collision[@name='skid_fl_collision']/geometry/sphere/radius").text
    )
    clearance = (bat_z - bat_h / 2.0) - (skid_z - skid_r)
    assert clearance >= 0.010, f"Battery clearance too small: {clearance*1000:.1f} mm"
    print(f"OK  Geometry: arm_tip={arm_tip:.4f} m, battery_clearance={clearance*1000:.1f} mm")


def check_airframe_parity(total_mass: float) -> None:
    assert AIRFRAME_FILE.is_file(), f"Missing canonical airframe: {AIRFRAME_FILE}"
    text = AIRFRAME_FILE.read_text(encoding="utf-8")

    md = ET.parse(PARTS_LIB / "modular_drone" / "model.sdf").getroot()
    motor_plugins = [
        p for p in md.findall(".//plugin") if "MulticopterMotorModel" in p.get("name", "")
    ]
    assert len(motor_plugins) == 4, f"Expected 4 MulticopterMotorModel plugins, found {len(motor_plugins)}"

    gz_kt = float(motor_plugins[0].findtext("motorConstant"))
    gz_km = float(motor_plugins[0].findtext("momentConstant"))
    gz_max_w = float(motor_plugins[0].findtext("maxRotVelocity"))

    params = {}
    for line in text.splitlines():
        m = re.match(r"^\s*param\s+set-default\s+(\S+)\s+(\S+)", line)
        if m:
            params[m.group(1)] = float(m.group(2))

    for i in range(4):
        km_key = f"CA_ROTOR{i}_KM"
        assert km_key in params, f"Missing {km_key} in {AIRFRAME_FILE.name}"
        assert abs(abs(params[km_key]) - gz_km) < 1e-6, (
            f"{km_key}={params[km_key]} != Gazebo momentConstant={gz_km}"
        )

    assert abs(params["SIM_GZ_EC_MAX1"] - gz_max_w) < 1e-6, (
        f"SIM_GZ_EC_MAX1={params['SIM_GZ_EC_MAX1']} != Gazebo maxRotVelocity={gz_max_w}"
    )

    hover_omega = math.sqrt((total_mass * 9.81 / 4.0) / gz_kt)
    expected_hover = hover_omega / gz_max_w
    thr_hover = params["MPC_THR_HOVER"]
    assert abs(thr_hover - expected_hover) < 0.05, (
        f"MPC_THR_HOVER={thr_hover:.3f} far from physics hover ratio={expected_hover:.3f}"
    )
    print(
        f"OK  Airframe parity: mass={total_mass:.3f} kg, KM=±{gz_km}, "
        f"MPC_THR_HOVER={thr_hover:.2f} (computed {expected_hover:.3f})"
    )


def main() -> int:
    total_mass = check_sdfs()
    check_chassis_geometry()
    check_airframe_parity(total_mass)
    print("ALL MODEL & AIRFRAME CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
