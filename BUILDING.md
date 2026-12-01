# Building

All three parts build on Windows 10/11 x64. Nothing outside this repository is needed except the tools listed.

## 1. The plugin: `dmc_style.dll`

Requirements: Visual Studio 2022 (workload "Desktop development with C++"), CMake 3.20 or newer (included with
Visual Studio).

```
cd plugin
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
```

Output: `plugin/build/Release/dmc_style.dll`.

Dependencies, all included in `plugin/third_party/`:
- Dear ImGui v1.92.0. Only `backends/imgui_impl_dx12.cpp/.h` are modified: a second pipeline state with additive
  blending and the `ImGui_ImplDX12_UseAdditiveBlend` draw callback (search for `dmc_style:`).
- stb_image v2.16 (PNG loading).
- REFramework plugin API headers (`reframework/API.h`, plugin API 1.15.0).
- Lua 5.4 sources (the plugin registers its functions into REFramework's Lua state).

The DLL is linked against the static C runtime and the Windows system libraries d3d12, dxgi, xaudio2 and ole32.

## 2. The importer: `DMC5 Audio Importer.exe`

Requirements: Python 3.13 from python.org (with tcl/tk), internet access for the pinned packages and vgmstream.

```
cd importer
powershell -ExecutionPolicy Bypass -File build.ps1
```

`build.ps1` creates a virtual environment, installs the pinned `requirements.txt` (numpy, PyInstaller), downloads
vgmstream r2168 from its official GitHub release, and runs PyInstaller. Output: `importer/dist/DMC5 Audio Importer.exe`.

Run without building: `pip install numpy`, put vgmstream's files in `importer/vgmstream/`, then
`python dmc5_importer.py`. Test mode without the window:
`python dmc5_importer.py --dmc5 "<DMC5 folder>" --out "<output folder>" --log "<log file>"`.

## 3. The rank art (optional, already in `mod/`)

Requirements: Python 3.13 with numpy, scipy, Pillow.

```
python art/clean_assets.py art/fonts art/out
python art/fx_assets.py art/out art/out/noise_src.png art/out
```

Then copy the PNGs from `art/out` (except `*_base.png` and `noise_src.png`) to `mod/reframework/data/dmc_style/img/`.

## 4. Assembling the mod

Copy `mod/reframework` into a release folder, add `plugin/build/Release/dmc_style.dll` as
`reframework/plugins/dmc_style.dll`. Players copy the `reframework` folder into the game folder.
