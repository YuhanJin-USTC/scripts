#!/usr/bin/env nu

source ../build_common.nu

# Build a PIC environment image. Example: bd_pic_envs warpx --dry-run
def main [
  program: string # epoch, smilei, smilei_spin or warpx
  --image-root: path = "/home/yuhanjin/Code_Program" # existing image tree
  --dry-run # check paths and print the build configuration
] {
  # Target configuration.
  let mpi_root = "/opt/intel/oneapi/mpi/2021.3.0"
  let packages = "build-essential gfortran openssh-client zlib1g-dev libnuma1 libpsm2-2 ibverbs-providers librdmacm1 intel-oneapi-mpi-devel-2021.3.0"
  let hdf5 = {
    HDF5_VERSION: "1.14.5"
    HDF5_PREFIX: "/opt/.local/program/hdf5"
    HDF5_SOURCE_DIR: "/opt/.local/program/source_code"
    PIP_INDEX: "https://pypi.tuna.tsinghua.edu.cn/simple"
  }
  let smilei = {
    template_name: "smilei_env.def.tmpl"
    docker_image: "ubuntu:20.04"
    apt_packages: $"($packages) cmake python3 python3-dev python3-pip"
    values: ($hdf5 | insert JOBS 8)
  }
  let target_configs = {
    epoch: {
      image: "Env/Epoch/epoch_env.sif"
      template_name: "epoch_env.def.tmpl"
      docker_image: "ubuntu:20.04"
      apt_packages: $"($packages) python3 python-is-python3 xxd"
      values: {}
    }
    smilei: ($smilei | insert image "Env/Smilei/smilei_env.sif")
    smilei_spin: ($smilei | insert image "Env/Smilei_Spin/smilei_spin_env.sif")
    warpx: {
      image: "Env/WarpX/warpx_env.sif"
      template_name: "warpx_env.def.tmpl"
      docker_image: "condaforge/miniforge3:26.9.4-2"
      apt_packages: $packages
      source_dir: "/home/yuhanjin/Source_Code/WarpX/WarpX_2026/warpx"
      values: ($hdf5 | merge {
        CONDA_PREFIX: "/opt/conda/envs/warpx-cpu-intelmpi-dev"
        CONDA_CHANNEL: "https://mirrors.tuna.tsinghua.edu.cn/anaconda/cloud/conda-forge"
        OPENPMD_VERSION: "0.17.1"
        JOBS: 2
      })
    }
  }

  if $program not-in ($target_configs | columns) {
    error make {msg: $"Unknown program: ($program)."}
  }
  let root = ($image_root | path expand)
  if $image_root == "" or $root == "/" or ($root | path type) != "dir" {
    error make {msg: $"Invalid image root: ($root)."}
  }
  let cfg = ($target_configs | get $program)
  let script_dir = ($env.CURRENT_FILE | path dirname | path expand)
  let template_path = ($script_dir | path join pic_env_defs $cfg.template_name)
  let image_path = ($root | path join $cfg.image)
  let work_dir = ($image_path | path dirname)
  check-path $work_dir "work directory"
  check-path $template_path "definition template"
  let engine = (select-engine)

  # Read dependency pins from the checkout used for the program image.
  let inputs = if $program == "warpx" {
    [dependencies.json requirements.txt requirements_mpi.txt]
    | each {|file| $cfg.source_dir | path join $file }
  } else { [] }
  for file in $inputs { check-path $file "WarpX dependency file" }
  let deps = if $program == "warpx" {
    let manifest = (open $inputs.0)
    {
      AMREX_REF: $manifest.commit_amrex
      PYAMREX_REF: $manifest.commit_pyamrex
      PICSAR_REF: $manifest.commit_picsar
      PYBIND11_REF: $manifest.commit_pybind11
    }
  } else { {} }
  let values = ({
    DOCKER_IMAGE: $cfg.docker_image
    APT_PACKAGES: $cfg.apt_packages
    MPI_ROOT: $mpi_root
  } | merge $cfg.values | merge $deps)

  title "PIC environment image build"
  field "Target" $program
  field "Mode" (if $dry_run { "dry-run" } else { "run" })
  field "Rule" "build with --force on a candidate, verify, then replace the image"
  field "Work dir" $work_dir
  field "Template" $template_path
  field "Base" $cfg.docker_image
  field "Image" $image_path
  field "Engine" $engine
  field "Overwrite" "only after verification"
  for file in $inputs { field "Dependency" $file }
  if $dry_run {
    status "DRY-RUN" "No files will be created or replaced."
    return
  }

  let start_dir = (pwd)
  let temp_dir = (mktemp -d -p $work_dir ".pic-env.XXXXXXXX")
  let temp_def = ($temp_dir | path join ($cfg.template_name | path parse | get stem))
  let candidate = ($temp_dir | path join ($image_path | path basename))
  try {
    step "[1/3] Preparing build inputs."
    for file in $inputs { cp $file $temp_dir }
    render-template $template_path $temp_def $values
    ensure-rendered $temp_def

    step "[2/3] Building environment image."
    cd $temp_dir
    sudo -E $engine build --force $candidate ($temp_def | path basename)
    if $env.LAST_EXIT_CODE != 0 { error make {msg: "Environment build failed."} }

    step "[3/3] Checking and publishing image."
    ^$engine exec --cleanenv $candidate sh -ec 'test -x "$I_MPI_ROOT/bin/mpicc" && test -x "$I_MPI_ROOT/bin/mpiexec" && test -d "$FI_PROVIDER_PATH"'
    if $env.LAST_EXIT_CODE != 0 { error make {msg: "Invalid Intel MPI environment."} }
    ^mv -fT -- $candidate $image_path
    if $env.LAST_EXIT_CODE != 0 { error make {msg: "Cannot publish environment image."} }
  } catch {|err|
    cd $start_dir
    clean-temp-dir $temp_dir
    error make {msg: (sentence $"Build failed: ($err.msg)")}
  }
  cd $start_dir
  clean-temp-dir $temp_dir
  status "OK" $"Build completed. Image file: ($image_path)"
}
