"""Run the FFT tapeout stages on a host with the course EDA environment."""
import argparse
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile

VIRTUOSO = Path(__file__).resolve().parent
ROOT = VIRTUOSO.parent
CHIP = "fft_top"
SEALED = "fft_top_sealring"
FINAL = "fft_top_final"
PLACED_GDS = ROOT / "innovus/GDS/fft_top.gds"
PLACED_VERILOG = ROOT / "innovus/HDL/PLACED/fft_top_placed_virtuoso.v"
DECKS = {
    "pads": "tsmc180nm_drc_pads_runset",
    "fullchip": "tsmc180nm_drc_fullchip",
    "polyfill": "tsmc180nm_drc_runset_polyfill",
    "metalfill": "tsmc180nm_drc_runset_metalfill",
    "lvs": "tsmc180nm_lvs_runset",
}
# Cadence CDL Out analog defaults for the course cell schematics.
CDL_OPTIONS = """simViewName = "schematic"
simSimulator = "auCdl"
simNotIncremental = nil
simReNetlistAll = nil
simViewList = '("auCdl" "schematic")
simStopList = '("auCdl")
hnlNetlistFileName = "cell.cdl"
resistorModel = ""
shortRES = 2000.0
preserveRES = 't
checkRESVAL = 't
checkRESSIZE = 'nil
preserveCAP = 't
checkCAPVAL = 't
checkCAPAREA = 'nil
preserveDIO = 't
checkDIOAREA = 't
checkDIOPERI = 't
checkCAPPERI = 'nil
simPrintInhConnAttributes = 'nil
checkScale = "meter"
checkLDD = 'nil
pinMAP = 'nil
preserveBangInNetlist = 'nil
shrinkFACTOR = 0.0
globalPowerSig = ""
globalGndSig = ""
displayPININFO = 't
preserveALL = 't
setEQUIV = ""
incFILE = ""
auCdlDefNetlistProc = "ansCdlSubcktCall"
allowNetNamesBeginningWithDigits = 'nil
"""


def require_file(path):
    if not path.is_file() or path.stat().st_size == 0:
        raise ValueError(f"Missing or empty file: {path}")
    return path


def run(command, cwd, log, env=None):
    print(f"{command[0]} → {log}", flush=True)
    with log.open("wb") as output:
        result = subprocess.run(command, cwd=cwd, stdout=output, stderr=subprocess.STDOUT, env=env)
    if result.returncode:
        raise ValueError(f"{command[0]} exited with status {result.returncode}; see {log}")


def skill(work, stage, call):
    script = stage / "run.il"
    result = stage / "skill.ok"
    # The marker is written only if both loading and the database operation succeed.
    script.write_text(
        f'result = errset(progn(load({json.dumps(str(VIRTUOSO / "tapeout.il"))}) '
        f'{call}) t)\n'
        f'when(car(result) port = outfile({json.dumps(str(result))}) '
        'fprintf(port "OK\\n") close(port))\n'
        'exit()\n'
    )
    run(["virtuoso", "-nograph", "-nocdsinit", "-restore", str(script),
         "-log", str(stage / "virtuoso.log")], work, stage / "skill.log")
    if not result.is_file():
        raise ValueError(f"Virtuoso did not complete the operation; see {stage / 'skill.log'}")


def layer_map(args):
    if args.layer_map is not None:
        return require_file(args.layer_map.resolve())
    pdk_dir = os.environ.get("pdk_dir")
    if not pdk_dir:
        raise ValueError("Source setup_env.sh on CADE or specify --layer-map.")
    return require_file(Path(pdk_dir) / "tsmc18/tsmc18.layermap")


def stream(args, stage, tool, library, cell, gds, refs=()):
    log = stage / f"{tool}-{library}-{cell}"
    command = [tool, "-library", library, "-topCell", cell, "-view", "layout",
               "-strmFile", str(gds), "-layerMap", str(layer_map(args)),
               "-logFile", str(log.with_suffix(".log"))]
    if tool == "strmin":
        require_file(gds)
        if refs:
            ref_file = stage / "reference-libraries.txt"
            ref_file.write_text("\n".join(refs) + "\n")
            command += ["-refLibList", str(ref_file), "-replaceBusBitChar"]
    run(command, args.work, log.with_suffix(".stdout"))
    if tool == "strmout":
        require_file(gds)


def gds_root(path, expected):
    """Get the fill root without assuming the output file name is its cell name."""
    structures = set()
    references = set()
    with require_file(path).open("rb") as gds:
        while header := gds.read(4):
            if len(header) != 4:
                raise ValueError(f"Truncated GDS record in {path}")
            length, record_type, _ = struct.unpack(">HBB", header)
            if length < 4 or length % 2:
                raise ValueError(f"Invalid GDS record in {path}")
            payload = gds.read(length - 4)
            if len(payload) != length - 4:
                raise ValueError(f"Truncated GDS record in {path}")
            if record_type == 6:  # STRNAME
                structures.add(payload.rstrip(b"\0").decode("ascii"))
            if record_type == 18:  # SNAME
                references.add(payload.rstrip(b"\0").decode("ascii"))
    roots = structures - references
    if expected in roots:
        return expected
    if len(roots) == 1:
        return roots.pop()
    raise ValueError(f"Expected one fill root in {path}; found {sorted(roots)}")


def calibre_tool(name):
    calibre_home = os.environ.get("CALIBRE_HOME")
    if not calibre_home:
        raise ValueError("Set CALIBRE_HOME by sourcing setup_env.sh on CADE.")
    return str(require_file(Path(calibre_home) / "bin" / name))


def lvs_verilog(path):
    text = require_file(path).read_text()
    # Corner pads continue the metal rails and have no extracted devices.
    text = re.sub(r"^[ \t]+pad_corner[ \t]+\S+[ \t]+\([^;]*\);[ \t]*\n", "", text, flags=re.M)
    header = re.search(rf"^module\s+{CHIP}\s*\(([^;]+)\);", text, re.M)
    if not header:
        raise ValueError(f"Missing {CHIP} module in {path}")
    ports = {port.strip() for port in header[1].split(",")}
    supplies = [name for name in ("VDD", "VSS") if name not in ports]
    if not supplies:
        return text
    end = text.index("endmodule", header.end())
    body = text[header.end():end]
    for name in supplies:
        body, count = re.subn(rf"^[ \t]*wire[ \t]+{name}[ \t]*;[ \t]*\n", "", body, flags=re.M)
        if count != 1:
            raise ValueError(f"Expected one {name} wire in {CHIP} in {path}")
    names = ", ".join(supplies)
    return (text[:header.start(1)] + names + "," + header[1] + ");\n"
            f"   inout {names};" + body + text[end:])


def lvs_source(args, stage):
    if args.source:
        return require_file(args.source)

    converter = calibre_tool("v2lvs")
    text = lvs_verilog(args.verilog)
    verilog = stage / f"{CHIP}_lvs.v"
    verilog.write_text(text)
    modules = set(re.findall(r"^module\s+(\w+)", text, re.M))
    # Innovus emits one instance header per line and omits the leaf definitions.
    instances = set(re.findall(r"^[ \t]+(\w+)[ \t]+\S+[ \t]+\(", text, re.M))
    cdl = stage / "cells.cdl"
    cells = stage / "cells"
    cells.mkdir()
    # Use the same schematic license family as the course Virtuoso setup.
    env = dict(os.environ, CDS_LOAD_ENV="addCWD")
    with cdl.open("w") as library:
        library.write("*.BUSDELIMITER [\n")
        for cell in sorted(instances - modules):
            lib = "PADS_LIB" if cell.startswith("pad_") else "SC_LIB"
            directory = cells / cell
            directory.mkdir()
            (directory / "cds.lib").write_text(f'INCLUDE "{VIRTUOSO / "cds.lib"}"\n')
            (directory / ".cdsenv").write_text('license VSELicenseCheckoutOrder string "XL, L"\n')
            (directory / "si.env").write_text(
                f'simLibName = "{lib}"\nsimCellName = "{cell}"\n{CDL_OPTIONS}'
            )
            run(["si", "-batch", "-command", "netlist"], directory, directory / "si.log", env=env)
            library.write(require_file(directory / "cell.cdl").read_text())
            library.write("\n")

    source = stage / f"{CHIP}.sp"
    run([converter, "-v", str(verilog), "-lsp", str(cdl), "-s", str(cdl), "-werror", "-o",
         str(source)], stage, stage / "v2lvs.log")
    print(f"LVS source: {source}", flush=True)
    return require_file(source)


def calibre_run(stage, kind, gds, cell, source=None):
    """Keep the course recipes and replace their example design paths."""
    mode = "lvs" if kind == "lvs" else "drc"
    directory = stage / kind
    directory.mkdir()
    template = VIRTUOSO / "calibre" / DECKS[kind]
    fields = {
        f"{mode}RunDir": directory,
        f"{mode}LayoutPaths": gds,
        f"{mode}LayoutPrimary": cell,
        f"{mode}LayoutLibrary": CHIP,
        f"{mode}LayoutGetFromViewer": 0,
        "cmnFDILayoutLibrary": CHIP,
        "cmnFDIDEFLayoutPath": f"{cell}.def",
    }
    if mode == "lvs":
        fields.update(
            lvsSourcePath=require_file(source),
            lvsSourcePrimary=CHIP,
            lvsSourceLibrary=CHIP,
            lvsSourceGetFromViewer=0,
            lvsSpiceFile="extracted.sp",
            lvsERCDatabase="erc.results",
            lvsERCSummaryFile="erc.summary",
            lvsReportFile="lvs.report",
        )
        output = directory / "lvs.report"
    else:
        is_fill = kind in ("polyfill", "metalfill")
        results = f"{kind}.gds" if is_fill else "drc.results"
        fields.update(
            drcResultsFile=results,
            drcSummaryFile="drc.summary",
            drcRHDBFile="drc.rhdb",
            drcDFMDefaultsResultsFile="drc.dfmDefaults.db",
        )
        output = directory / (results if is_fill else "drc.summary")

    lines = []
    for line in template.read_text().splitlines():
        key, separator, value = line.partition(":")
        name = key.removeprefix("*")
        if name in fields:
            value = f" {fields.pop(name)}"
        if name == f"{mode}RulesFile":
            value = str(require_file(Path(os.path.expandvars(value.strip()))))
            value = f" {value}"
        lines.append(f"{key}:{value}" if separator else line)
    lines.extend(f"*{name}: {value}" for name, value in fields.items())
    runset = directory / "calibre.runset"
    runset.write_text("\n".join(lines) + "\n")
    run([calibre_tool("calibre"), "-gui", f"-{mode}", "-runset", str(runset), "-batch"],
        directory, directory / "calibre.log")
    return require_file(output)


def check_reports(drc, lvs):
    drc_text = drc.read_text(errors="replace")
    total = re.search(r"^\s*TOTAL DRC Results Generated\s*[:=]\s*(\d+)\b", drc_text, re.M)
    lvs_text = lvs.read_text(errors="replace")
    comparison = lvs_text.partition("OVERALL COMPARISON RESULTS")[2]
    status = re.search(r"#[ \t]*(CORRECT|INCORRECT|NOT COMPARED)[ \t]*#", comparison)
    if not total or not status:
        raise ValueError(f"Could not read Calibre result status; inspect {drc} and {lvs}")
    if int(total[1]) or status[1] != "CORRECT":
        raise ValueError(f"DRC results: {total[1]}, LVS: {status[1]}; inspect {drc} and {lvs}")
    print(f"DRC reports zero results and LVS reports CORRECT. Review {drc} and {lvs}.")


def execute(args):
    args.work = args.work.resolve()
    args.work.mkdir(parents=True, exist_ok=True)
    cds_lib = args.work / "cds.lib"
    if not cds_lib.exists():
        cds_lib.write_text(f'INCLUDE "{VIRTUOSO / "cds.lib"}"\n')
    cds_init = args.work / ".cdsinit"
    if not cds_init.is_symlink() and not cds_init.exists():
        cds_init.symlink_to(VIRTUOSO / ".cdsinit")
    stage = Path(tempfile.mkdtemp(prefix=f"{args.command}-", dir=args.work))
    print(f"Run directory: {stage}", flush=True)
    gds = stage / "layout.gds"

    if args.command == "import":
        require_file(args.gds)
        layer_map(args)
        skill(args.work, stage, f'fftTapeoutPrepareImport("{CHIP}" "{CHIP}")')
        stream(args, stage, "strmin", CHIP, CHIP, args.gds, ("SC_LIB", "PADS_LIB"))
        skill_dir = stage / "check-layout"
        skill_dir.mkdir()
        skill(args.work, skill_dir, f'fftTapeoutOpen("{CHIP}" "{CHIP}")')
    elif args.command == "seal":
        skill(args.work, stage, f'fftTapeoutSeal("{CHIP}" "{CHIP}" "{SEALED}")')
    elif args.command in ("check-pads", "verify"):
        pad_check = args.command == "check-pads"
        cell = CHIP if pad_check else args.cell
        source = lvs_source(args, stage)
        if pad_check:
            skill(args.work, stage, f'fftTapeoutAddPowerPins("{CHIP}" "{cell}")')
        stream(args, stage, "strmout", CHIP, cell, gds)
        drc = calibre_run(stage, "pads" if pad_check else "fullchip", gds, cell)
        lvs = calibre_run(stage, "lvs", gds, cell, source)
        check_reports(drc, lvs)
        if not pad_check:
            print(f"Verified GDS: {gds}")
    elif args.command == "fill":
        stream(args, stage, "strmout", CHIP, SEALED, gds)
        masters = []
        for kind in ("polyfill", "metalfill"):
            fill_gds = calibre_run(stage, kind, gds, SEALED)
            cell = gds_root(fill_gds, f"{SEALED}_{kind}")
            library = f"fft_{kind}_{stage.name.split('-', 1)[1]}"
            setup = stage / f"init-{kind}"
            setup.mkdir()
            skill(args.work, setup, f'fftTapeoutLibrary("{library}")')
            stream(args, stage, "strmin", library, cell, fill_gds)
            masters.extend((library, cell))
        parameters = " ".join(map(json.dumps, (CHIP, SEALED, *masters, args.cell)))
        skill(args.work, stage, f"fftTapeoutMerge({parameters})")


def absolute_path(value):
    return Path(value).expanduser().resolve()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=absolute_path, default=ROOT / "build/tapeout")
    parser.add_argument("--layer-map", type=absolute_path,
                        help="Defaults to $pdk_dir/tsmc18/tsmc18.layermap")
    stages = parser.add_subparsers(dest="command", required=True)
    stages.add_parser("import", help="Stream in the placed FFT GDS").add_argument(
        "--gds", type=absolute_path, default=PLACED_GDS)
    stages.add_parser("seal", help="Center the FFT in the foundry sealring")
    for name in ("check-pads", "verify"):
        check = stages.add_parser(name, help="Add power pad pins and run DRC and LVS" if name == "check-pads" else
                                  "Stream out the final cell and run full-chip DRC and LVS")
        source = check.add_mutually_exclusive_group()
        source.add_argument("--source", type=absolute_path, help="Use an existing LVS SPICE file")
        source.add_argument("--verilog", type=absolute_path, default=PLACED_VERILOG,
                            help="Placed Verilog to convert (defaults to the Innovus export)")
        if name == "verify":
            check.add_argument("--cell", default=FINAL)
    fill = stages.add_parser("fill", help="Generate both fills and assemble the final cell")
    fill.add_argument("--cell", default=FINAL)
    args = parser.parse_args()
    try:
        execute(args)
    except (ValueError, OSError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
