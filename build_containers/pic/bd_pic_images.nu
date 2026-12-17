#!/usr/bin/env nu

source ../build_common.nu

# Build a local PIC program image. Example: bd_pic_images epoch2d --dry-run
def main [
  program: string # epoch1d, epoch2d, epoch3d, smilei, smilei_spin or warpx
  --image-root: path = "/home/yuhanjin/Code_Program" # existing image tree
  --dry-run # check paths and print the build configuration
] {
  # Target configuration.
  let mpi_root = "/opt/intel/oneapi/mpi/2021.3.0"
  let hdf5_root = "/opt/.local/program/hdf5"
  let conda_prefix = "/opt/conda/envs/warpx-cpu-intelmpi-dev"
  let epoch = {
    source_dir: "/home/yuhanjin/Source_Code/Epoch/Epoch_2025/epoch"
    env_image: "Env/Epoch/epoch_env.sif"
    template_name: "epoch.def.tmpl"
    build_dir: "/opt/.local/program/epoch_build"
    jobs: 8
    compiler: "gfortran"
    excludes: [Data bin obj lib "*.mod" sdf_source_info.f90]
  }
  let smilei = {
    template_name: "smilei.def.tmpl"
    build_dir: "/opt/.local/program/smilei_build"
    jobs: 8
    exec_name: "smilei"
    excludes: [build smilei smilei_test benchmarks validation doc]
    clean_items: "build"
    options: "GNU C++, Intel MPI, OpenMP, parallel HDF5"
  }
  let target_configs = {
    epoch1d: ($epoch | insert image "Epoch/Epoch1d/epoch_epoch1d.sif")
    epoch2d: ($epoch | insert image "Epoch/Epoch2d/epoch_epoch2d.sif")
    epoch3d: ($epoch | insert image "Epoch/Epoch3d/epoch_epoch3d.sif")
    smilei: ($smilei | merge {
      source_dir: "/home/yuhanjin/Source_Code/Smilei/Smilei_2025/Smilei"
      env_image: "Env/Smilei/smilei_env.sif"
      image: "Smilei/Smilei_v5_1/Smilei_v5_1.sif"
    })
    smilei_spin: ($smilei | merge {
      source_dir: "/home/yuhanjin/Source_Code/Smilei/Smilei_Spin_2025/Smilei_Spin"
      env_image: "Env/Smilei_Spin/smilei_spin_env.sif"
      image: "Smilei_Spin/Smilei_Spin_v2_2_New/Smilei_Spin.sif"
    })
    warpx: {
      source_dir: "/home/yuhanjin/Source_Code/WarpX/WarpX_2026/warpx"
      env_image: "Env/WarpX/warpx_env.sif"
      image: "WarpX/WarpX_v26_12/WarpX_v26_12.sif"
      template_name: "warpx.def.tmpl"
      build_dir: "/opt/.local/program/warpx_build"
      jobs: 2
      exec_name: ($conda_prefix | path join bin python)
      warpx_prefix: "/opt/warpx"
      warpx_deps: "/opt/.local/program/source_code"
      version: "26.12"
      dims: "1;2;3;RZ;RCYLINDER;RSPHERE"
      excludes: [build _tmppythonbuild "*.egg-info" CMakeCache.txt CMakeFiles]
      clean_items: "build _tmppythonbuild Python/pywarpx.egg-info"
      options: "Release, GNU C++, Intel MPI, OpenMP, double, FFT, QED, EB, openPMD, PICMI"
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
  let template_path = ($script_dir | path join pic_defs $cfg.template_name)
  let source_dir = ($cfg.source_dir | path expand)
  let env_image = ($root | path join $cfg.env_image)
  let image_path = ($root | path join $cfg.image)
  let work_dir = ($image_path | path dirname)
  check-path $source_dir "source directory"
  check-path $work_dir "work directory"
  check-path $env_image "environment image"
  check-path $template_path "definition template"
  let engine = (select-engine)

  let is_epoch = ($program | str starts-with "epoch")
  let sources = if $is_epoch {
    check-path ($source_dir | path join $program Makefile) "EPOCH Makefile"
    check-path ($source_dir | path join SDF FORTRAN Makefile) "SDF Makefile"
    [$program SDF/FORTRAN]
  } else {
    if $program == "warpx" {
      let manifest = (open ($source_dir | path join dependencies.json))
      if $manifest.version_warpx != $cfg.version {
        error make {msg: "WarpX source version does not match the configured image."}
      }
      check-path ($source_dir | path join CMakeLists.txt) "WarpX CMake project"
    } else {
      check-path ($source_dir | path join makefile) "Smilei makefile"
    }
    ["."]
  }

  title "PIC program image build"
  field "Target" $program
  field "Mode" (if $dry_run { "dry-run" } else { "run" })
  field "Rule" "archive source, build with --force on a candidate, verify, then replace the image"
  field "Source" $source_dir
  field "Env image" $env_image
  field "Work dir" $work_dir
  field "Template" $template_path
  field "Image" $image_path
  field "Engine" $engine
  field "Overwrite" "only after verification"
  if $dry_run {
    status "DRY-RUN" "No files will be created or replaced."
    return
  }

  let start_dir = (pwd)
  let temp_dir = (mktemp -d -p $work_dir ".pic-build.XXXXXXXX")
  let temp_def = ($temp_dir | path join ($cfg.template_name | path parse | get stem))
  let candidate = ($temp_dir | path join ($image_path | path basename))
  try {
    step "[1/3] Archiving source and rendering definition."
    let tar_name = "generic_source.tar.gz"
    let archive = ($temp_dir | path join $tar_name)
    let excludes = ([.git .github __pycache__ "*.pyc" "*.o" "*.sif" "Results_*"]
      | append $cfg.excludes | each {|item| $"--exclude=($item)" })
    let base = ($source_dir | path basename)
    let members = ($sources | each {|src| if $src == "." { $base } else { $base | path join $src } })
    ^tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -czf $archive ...$excludes -C ($source_dir | path dirname) ...$members
    if $env.LAST_EXIT_CODE != 0 { error make {msg: "Source archive failed."} }

    let sha = (file-sha256 $archive)
    let short_sha = ($sha | str substring 0..11)
    let values = {
      ENV_IMAGE: $env_image
      ENV_SHA256: (file-sha256 $env_image)
      SOURCE_SHA256: $sha
      TAR_NAME: $tar_name
      TAR_TARGET: "/opt/.local/program/source.tar.gz"
      BUILD_DIR: $cfg.build_dir
      JOBS: $cfg.jobs
      MPI_ROOT: $mpi_root
      EXEC_NAME: ($cfg.exec_name? | default $program)
    }
    let options = if $is_epoch {
      {
        EPOCH_COMPILER: $cfg.compiler
        EPOCH_DIM: $program
        COMPILE_OPTIONS: $"($program), ($cfg.compiler), Intel MPI, Generic"
        CLEAN_ITEMS: $"($program)/obj SDF/FORTRAN/obj"
      }
    } else if $program == "warpx" {
      {
        WARPX_PREFIX: $cfg.warpx_prefix
        WARPX_DEPS: $cfg.warpx_deps
        WARPX_DIMS: $cfg.dims
        CONDA_PREFIX: $conda_prefix
        HDF5_ROOT: $hdf5_root
        SOURCE_VERSION: $"($cfg.version)-($short_sha)"
        COMPILE_OPTIONS: $"($cfg.options), ($cfg.dims)"
        CLEAN_ITEMS: $cfg.clean_items
      }
    } else {
      {
        HDF5_ROOT: $hdf5_root
        SOURCE_VERSION: $"($program)-($short_sha)"
        COMPILE_OPTIONS: $cfg.options
        CLEAN_ITEMS: $cfg.clean_items
      }
    }
    field "Source SHA-256" $sha
    render-template $template_path $temp_def ($values | merge $options)
    ensure-rendered $temp_def

    step "[2/3] Building program image."
    cd $temp_dir
    sudo -E $engine build --force $candidate ($temp_def | path basename)
    if $env.LAST_EXIT_CODE != 0 { error make {msg: "Program build failed."} }

    step "[3/3] Checking and publishing image."
    let binary = if $program == "warpx" { "warpx.2d" } else { $values.EXEC_NAME }
    ^$engine exec --cleanenv $candidate sh -ec 'exe=$(command -v "$1"); libs=$(ldd "$exe"); echo "$libs" | grep "libmpi.so"; ! echo "$libs" | grep "not found"' sh $binary
    if $env.LAST_EXIT_CODE != 0 { error make {msg: "Invalid program or MPI libraries."} }
    ^mv -fT -- $candidate $image_path
    if $env.LAST_EXIT_CODE != 0 { error make {msg: "Cannot publish program image."} }
  } catch {|err|
    cd $start_dir
    clean-temp-dir $temp_dir
    error make {msg: (sentence $"Build failed: ($err.msg)")}
  }
  cd $start_dir
  clean-temp-dir $temp_dir

  status "OK" $"Build completed. Image file: ($image_path)"
  field "Run test" $"nu '($script_dir | path join 'test_pic_images.nu')' ($program) --image-root '($root)'"
}

def file-sha256 [file: path] {
  let result = (^sha256sum -- $file | complete)
  if $result.exit_code != 0 { error make {msg: $result.stderr} }
  $result.stdout | split row " " | first
}
