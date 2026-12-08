"""Build the screen TWeCall application using a compiled Air8101 106 core."""
import argparse
import json
import logging
from pathlib import Path
import re
import shutil
import struct
import sys
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]
COMMON_FONT = ROOT.parents[1] / "ui/hzfont/NotoSansSC_subset.ttf"
MODULES = ("main", "config", "board", "call_model", "call_ui", "tc_call_service",
           "https_json", "incoming_call", "ringtone", "contact_notes", "font_coverage",
           "provisioning", "provisioning_store", "provisioning_ui")
ASSETS = ("wc_font.ttf", "OFL.txt", "incoming_ring.wav", "hangup.png", "mic.png",
          "mic_off.png", "speaker.png", "speaker_off.png", "video.png", "video_off.png")
ENVIRONMENTS = ("release", "development", "trial")
BYTECODE_HEADER = bytes.fromhex("1b4c7561530019930d0a1a0a0404040808")


def collect_sources(entry_image=None, environment=None, backend_url=None, board_config=None,
                    board="air8101-evb", open_trial_from_wechat=False, device_config=None):
    files = {name + ".lua": (ROOT / (name + ".lua")).read_bytes() for name in MODULES}
    files.update({name: (ROOT / "assets" / name).read_bytes() for name in ASSETS})
    files["board_config.lua"] = Path(board_config).read_bytes() if board_config else files["config.lua"]
    settings = ['local config = require("board_config")']
    if board == "air8608u":
        for name in ("board_air8608u", "face_ui", "face_service"):
            files[name + ".lua"] = (ROOT / (name + ".lua")).read_bytes()
        files["exfacecam.lua"] = (ROOT.parents[4] / "script/libs/exfacecam.lua").read_bytes()
        settings.append('config = require("board_air8608u")(config)')
    if device_config:
        files["tc_iot_config.lua"] = Path(device_config).read_bytes()
        settings.append('config.provisioning_mode = "manual"')
    else:
        environment = environment or "trial"
        if environment not in ENVIRONMENTS:
            raise ValueError("Unknown mini-program environment")
        if open_trial_from_wechat:
            if environment != "trial" or entry_image:
                raise ValueError("Select an existing trial or its entry PNG")
            settings += ["config.onboarding.entry_image = nil", "config.onboarding.open_existing_miniprogram = true"]
        else:
            if environment != "trial" and not entry_image:
                raise ValueError("Supply the official PNG for this mini-program environment")
            png = Path(entry_image or ROOT / "assets/miniprogram_entry.png").read_bytes()
            if not png.startswith(b"\x89PNG\r\n\x1a\n") or len(png) < 24 or not all(0 < n <= 2048 for n in struct.unpack(">II", png[16:24])):
                raise ValueError("Invalid mini-program PNG or dimensions")
            files["miniprogram_entry.png"] = png
            settings.append('config.onboarding.entry_image = "/luadb/miniprogram_entry.png"')
        settings += ['config.provisioning_mode = "air8608"',
                     'config.onboarding.voip_type = ' + str(ENVIRONMENTS.index(environment))]
        if backend_url:
            if not backend_url.startswith("https://") or not backend_url.endswith("/api/twecall"):
                raise ValueError("Expected an HTTPS /api/twecall URL")
            settings.append("config.onboarding.backend_base_url = " + json.dumps(backend_url))
    files["config.lua"] = ("\n".join(settings + ['config.stage = "call"', "return config", ""])).encode()
    return files


def package(base, output, tools, files):
    sys.path.insert(0, str(tools.resolve()))
    import luacore
    from lua_script import CheckScript, SOC_CORE_SUFFIX

    luacore.WIN32_FILE_PATH = str(tools.resolve() / "win32")
    merger = CheckScript(logging.getLogger(__name__))
    merger.core_suffix = SOC_CORE_SUFFIX
    with TemporaryDirectory(dir=output) as compiled:
        for name, data in sorted(files.items()):
            if name.endswith(".lua"):
                ok, data = luacore.compile_lua(data, name, luacore.VARIANT_53_64, luacore.DEBUG_LINE)
                if not ok or not data.startswith(BYTECODE_HEADER):
                    raise ValueError(f"Lua 5.3 compilation failed for {name}")
                name += "c"
            (Path(compiled) / name).write_bytes(data)
            merger.resource_list.append(name)
        ok, script = merger.merge_soc_script(compiled, merger.resource_list)
        if not ok:
            raise ValueError(script)
    script += bytes(-len(script) % 1024)
    with ZipFile(base) as firmware:
        info = json.loads(firmware.read("info.json"))
        fs = info["rom"]["fs"]
        if (info["chip"]["type"] != "bk72xx" or info["fota"]["fw_num"] != 106
                or (info["script"]["lua"], info["script"]["bitw"]) != ("5.3", 64)
                or not fs["script"]["bkcrc"] or "tc_iot" not in info["clibs"]):
            raise ValueError("A TWeCall-enabled Air8101 106 core with 64-bit Lua 5.3 is required")
        offset = int(info["download"]["script_addr"], 16)
        physical_bytes = ((len(script) // 32 * 34 + 4095) // 4096) * 4096
        if (firmware.getinfo(info["rom"]["file"]).file_size > offset
                or len(script) > fs["script"]["size"] * 1024
                or offset + physical_bytes > int(fs["fota"]["offset"], 16)):
            raise ValueError("Application exceeds the core's script partition")
        main = files["main.lua"].decode("utf8")
        project = re.search(r'^PROJECT\s*=\s*"(\w+)"', main, re.M)[1]
        version = re.search(r'^VERSION\s*=\s*"([\d.]+)"', main, re.M)[1]
        info["user"].update(project=project, version=version)
        name = f"{project}_{version}_{base.stem}.soc"
        output.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(dir=output) as work:
            temp = Path(work) / name
            with ZipFile(temp, "w", ZIP_DEFLATED) as soc:
                for item in firmware.infolist():
                    if item.filename not in ("info.json", "script.bin"):
                        soc.writestr(item, firmware.read(item))
                soc.writestr("info.json", json.dumps(info, ensure_ascii=False, indent=2).encode())
                # Luatools frames the raw LuaDB with the BK flash CRC at download time.
                soc.writestr("script.bin", script)
            with ZipFile(temp) as soc:
                if soc.testzip() or soc.read("script.bin") != script:
                    raise ValueError("SOC archive verification failed")
            temp.replace(output / name)
    print(f"{output / name} (LuaDB {len(script)} bytes)")


def main(manual=False):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", type=Path, help="Compiled normal Air8101 106 .soc")
    parser.add_argument("--luatools", type=Path, help="luatools_py3 checkout")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--board", choices=("air8101-evb", "air8608u"), default="air8101-evb")
    parser.add_argument("--board-config", type=Path)
    if manual:
        parser.add_argument("--device-config", type=Path, required=True)
    else:
        parser.add_argument("--entry-image", type=Path)
        parser.add_argument("--entry-environment", choices=ENVIRONMENTS, default="trial")
        parser.add_argument("--open-trial-from-wechat", action="store_true")
        parser.add_argument("--backend-url")
        parser.add_argument("--scripts-zip", type=Path, help="Existing product archive with luatools/ members")
    parser.add_argument("--sources-only", action="store_true")
    args = parser.parse_args()
    if not args.sources_only and not (args.base and args.luatools):
        parser.error("Building a .soc requires --base and --luatools")
    if getattr(args, "scripts_zip", None):
        with ZipFile(args.scripts_zip) as scripts:
            files = {i.filename[9:]: scripts.read(i) for i in scripts.infolist()
                     if i.filename.startswith("luatools/") and not i.is_dir()}
        if ("main.lua" not in files or "tc_iot_config.lua" in files or
                any("/" in n or "\\" in n or ":" in n or n in (".", "..") for n in files)):
            parser.error("Expected a flat public product script archive")
    else:
        files = collect_sources(getattr(args, "entry_image", None), getattr(args, "entry_environment", None),
                                getattr(args, "backend_url", None), args.board_config, args.board,
                                getattr(args, "open_trial_from_wechat", False), getattr(args, "device_config", None))
    args.output.mkdir(parents=True, exist_ok=True)
    runtime = args.output / "luatools"
    runtime.mkdir(exist_ok=True)
    if set(p.name for p in runtime.iterdir()) - files.keys():
        parser.error("Output contains scripts from a different configuration. Choose a fresh output directory")
    for name, data in files.items():
        (runtime / name).write_bytes(data)
    filesystem = args.output / "filesystem"
    filesystem.mkdir(exist_ok=True)
    shutil.copyfile(COMMON_FONT, filesystem / "wc_common.ttf")
    if not args.sources_only:
        package(args.base, args.output, args.luatools, files)


if __name__ == "__main__":
    main()
