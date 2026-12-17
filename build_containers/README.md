# Container Builds

Container-image workflows are divided into independent PIC and
post-processing subtrees. Both select Apptainer when available and otherwise
Singularity.

## Layout

```text
build_containers/
├── AGENTS.md
├── README.md
├── build_common.nu
├── pic/
│   ├── bd_pic_envs.nu
│   ├── bd_pic_images.nu
│   ├── test_pic_images.nu
│   ├── pic_env_defs/
│   ├── pic_defs/
│   └── pic_test_inputs/
└── post_process/
    ├── bd_post_process_images.nu
    └── post_process_defs/
```

The PIC and post-processing pipelines share only generic output helpers and
template rendering. Their target records, definitions, dependencies, builds,
and validation remain separate.

## PIC Environment Images

Run one environment build per program family, then build the program images
and test them separately. From the scripts repository, for example,

```bash
nu build_containers/pic/bd_pic_envs.nu epoch --dry-run
nu build_containers/pic/bd_pic_envs.nu epoch
nu build_containers/pic/bd_pic_images.nu epoch2d
nu build_containers/pic/test_pic_images.nu epoch2d
```

The image root defaults to `/home/yuhanjin/Code_Program`. The root and listed
parent directories must already exist. Pass `--image-root PATH` to **each**
command to select an independent tree. All environment reads and program
writes then use that tree. Source checkouts and test inputs stay unchanged.

| Environment target | SIF relative to the root | Base |
| --- | --- | --- |
| `epoch` | `Env/Epoch/epoch_env.sif` | Ubuntu 20.04 |
| `smilei` | `Env/Smilei/smilei_env.sif` | Ubuntu 20.04 |
| `smilei_spin` | `Env/Smilei_Spin/smilei_spin_env.sif` | Ubuntu 20.04 |
| `warpx` | `Env/WarpX/warpx_env.sif` | Miniforge3 26.9.4-2 |

Each environment installs GNU compilers and Intel MPI 2021.3.0. EPOCH
includes the Python and xxd tools used by its source packers. Both Smilei
builds include Python development headers, NumPy and SciPy. They share the
same template and build parallel HDF5 1.14.5 with the Intel MPI wrappers,
as does WarpX. The four standalone Intel MPI `libmpi.dbg` files are removed.
The libraries, headers, compiler wrappers and `I_MPI_DEBUG` remain available.

## PIC Program Images

| Target | Environment | SIF relative to the root |
| --- | --- | --- |
| `epoch1d` | `epoch` | `Epoch/Epoch1d/epoch_epoch1d.sif` |
| `epoch2d` | `epoch` | `Epoch/Epoch2d/epoch_epoch2d.sif` |
| `epoch3d` | `epoch` | `Epoch/Epoch3d/epoch_epoch3d.sif` |
| `smilei` | `smilei` | `Smilei/Smilei_v5_1/Smilei_v5_1.sif` |
| `smilei_spin` | `smilei_spin` | `Smilei_Spin/Smilei_Spin_v2_2_New/Smilei_Spin.sif` |
| `warpx` | `warpx` | `WarpX/WarpX_v26_12/WarpX_v26_12.sif` |

Both builders run by default. `--dry-run` checks prerequisites without
writing files. A real build needs sudo and space beside the target for
the candidate SIF and build inputs. The engine uses `--force` on the
candidate. The builder checks the candidate before a same-filesystem rename
replaces the selected SIF. A failed build or check leaves the previous SIF
in place. The program builder prints the test command without running it.

Program builds archive the local checkout including uncommitted source edits.
Archive members have normalized ordering, timestamps and ownership. Git
metadata, old objects and run directories are excluded. Inspect the SIF
labels `pic.source.sha256`, `pic.environment.sha256` and `pic.build.options`
for the packaged source, environment SIF and build options. The source hash
identifies the archive content, not a Git commit or a reproducible SIF hash.

- EPOCH uses only the Generic checkout at
  `/home/yuhanjin/Source_Code/Epoch/Epoch_2025/epoch`. It packages the
  selected dimension with its tables and SDF/FORTRAN, keeps the Makefile
  physics flags, and builds both with Intel MPI `mpif90`. Historical Photon
  Probe and QED variants are outside these targets.
- Smilei uses `/home/yuhanjin/Source_Code/Smilei/Smilei_2025/Smilei`.
  Smilei-Spin uses `/home/yuhanjin/Source_Code/Smilei/Smilei_Spin_2025/Smilei_Spin`.
  Both use `SMILEICXX` with Intel MPI `mpicxx`, keep `smilei`,
  `smilei_test`, `makefile`, `src`, `scripts`, `happi` and `tools`,
  and remove the intermediate `build` directory. EPOCH and Smilei use eight
  build jobs.

Local runs use the image MPI. An unset or empty `FI_PROVIDER_PATH` defaults
to `$I_MPI_ROOT/libfabric/lib/prov`. Explicit settings are preserved.
The [Slurm templates](../run/README.md#pic-slurm-examples) launch with the
host MPI, bind the site libraries and select the cluster provider.

### WarpX 26.12

```nu
bd_pic_envs warpx
bd_pic_images warpx
test_pic_images warpx
```

The source is `/home/yuhanjin/Source_Code/WarpX/WarpX_2026/warpx`. The
networked environment build reads its `dependencies.json` and Python
requirements. It creates the Miniforge environment `warpx-cpu-intelmpi-dev`
using mamba. The Conda Python 3.12 executable is
`/opt/conda/envs/warpx-cpu-intelmpi-dev/bin/python` for compilation, local
PICMI and Slurm. No interactive environment activation is needed.

Conda supplies build and science packages including FFTW, BLAS++ and LAPACK++.
The MPI-dependent components use Intel MPI, including parallel HDF5,
mpi4py, h5py and openPMD-api 0.17.1 with the HDF5 backend. ADIOS2 is off.
The environment keeps AMReX, pyAMReX, PICSAR and pybind11 sources under
`/opt/.local/program/source_code` for offline program builds.

After a source-only edit, run `bd_pic_images warpx` and `test_pic_images warpx`.
Rebuild the environment first when dependency pins or Python requirements
change. A new release also requires matching versioned paths in the builders,
tests and [launchers](../run/README.md#warpx-targets).

The Release build uses two jobs, MPI, OpenMP, double precision for fields
and particles, FFT, QED, EB and the upstream CMake `pip_install` target.
Geometry-specific limitations apply. Python IPO is disabled to limit build
memory. The program keeps its sources in `/opt/.local/program/warpx_build`
and exposes six `/opt/warpx/bin/warpx.<geometry>` executables. Its runscript
invokes the Conda Python interpreter. Select Hybrid-PIC with
`algo.maxwell_solver = hybrid` or `picmi.HybridPICSolver` in the input.
See [WarpX build options](https://warpx.readthedocs.io/en/latest/install/cmake.html)
and [Hybrid-PIC parameters](https://warpx.readthedocs.io/en/latest/usage/parameters.html#maxwell-solver-kinetic-fluid-hybrid).

## PIC Smoke Tests

```nu
test_pic_images all --dry-run
test_pic_images smilei_spin
test_pic_images warpx2d
test_pic_images warpx_picmi --image-root /path/to/images
```

Nushell checks the complete selection before starting. Each target has one
[input directory](pic/pic_test_inputs/) and runs for two steps with one and
two MPI ranks, `OMP_NUM_THREADS=1` and separate temporary work directories.
Successful runs are cleaned up. A failure stops the sequence and reports the
retained directory for diagnosis. Preview prints the actual launch commands.

| Target | Key checks |
| --- | --- |
| `epoch1d`, `epoch2d`, `epoch3d` | SDF step, time and domain decomposition |
| `smilei` | Scalar history and HDF5 field data |
| `smilei_spin` | `boris+TBMT+SG` with `sg_vacuum=False`, spin and momentum diagnostics |
| `warpx1d`, `warpx2d`, `warpx3d`, `warpxrz` | Hybrid-PIC counts and time, plus the 2D openPMD HDF5 Bz field |
| `warpxrcylinder`, `warpxrsphere` | Radial Yee runs with finite particle counts |
| `warpx_picmi` | 2D Python Hybrid-PIC, final step and time |

`test_pic_images warpx` expands to all seven WarpX inputs (14 runs).
`test_pic_images all` covers 12 inputs (24 runs). The local launcher target
`warpx` selects PICMI. These short tests cover initialization, stepping and
output. Cross-node communication and physical accuracy need separate checks.

## EPOCH Jupyter Post-Processing Image

The post-processing target is `epoch`.

```bash
nu build_containers/post_process/bd_post_process_images.nu epoch --dry-run
nu build_containers/post_process/bd_post_process_images.nu epoch
```

The image uses `python:3.12-slim-bookworm`, the configured Tsinghua PyPI
index, and fixed JupyterLab, ipykernel, NumPy, SciPy, Matplotlib, h5py, pandas,
and `sdfr` versions. It is written to
`/home/yuhanjin/Code_Program/Post_Process/Epoch/epoch_jupyter.sif`.

Research data and notebooks are not embedded. SDF reads, transfers, cluster
execution, scheduler use, and Jupyter tunnels are separate explicitly
authorized workflows.

## Safety and Validation

The builders and smoke tests are real by default; `--dry-run` is the preview.
A dry run still reads configured paths and requires authorization for those
roots. PIC builds publish checked candidates. Post-processing builds use
`--force` on the configured SIF.

Run `nu --ide-check 100` on changed Nushell files. For templates, compare
every placeholder with its renderer record and confirm no placeholder remains
unresolved. Do not run a real container build or smoke test solely for
validation.
