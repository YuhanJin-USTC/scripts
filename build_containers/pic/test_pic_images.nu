#!/usr/bin/env nu

source ../build_common.nu

const WARPX_PYTHON = "/opt/conda/envs/warpx-cpu-intelmpi-dev/bin/python"

# Run each selected PIC input for two steps with one and two MPI ranks.
#
# Examples:
#   test_pic_images all --dry-run
#   test_pic_images warpx
#   test_pic_images warpx2d --image-root /path/to/images
def main [
  program: string = "all" # all, epoch1d/2d/3d, smilei, smilei_spin, warpx, warpx1d/2d/3d, warpxrz, warpxrcylinder, warpxrsphere or warpx_picmi
  --image-root: path = "/home/yuhanjin/Code_Program" # existing image tree
  --dry-run # preview commands without creating directories or running simulations
] {
  # Test target configuration.
  let warpx_image = "WarpX/WarpX_v26_12/WarpX_v26_12.sif"
  let test_configs = {
    epoch1d: {image: "Epoch/Epoch1d/epoch_epoch1d.sif", input: "input.deck", command: "epoch1d"}
    epoch2d: {image: "Epoch/Epoch2d/epoch_epoch2d.sif", input: "input.deck", command: "epoch2d"}
    epoch3d: {image: "Epoch/Epoch3d/epoch_epoch3d.sif", input: "input.deck", command: "epoch3d"}
    smilei: {image: "Smilei/Smilei_v5_1/Smilei_v5_1.sif", input: "smoke.py", command: "smilei"}
    smilei_spin: {image: "Smilei_Spin/Smilei_Spin_v2_2_New/Smilei_Spin.sif", input: "smoke.py", command: "smilei"}
    warpx1d: {image: $warpx_image, input: "inputs_1d", command: "/opt/warpx/bin/warpx.1d"}
    warpx2d: {image: $warpx_image, input: "inputs_2d", command: "/opt/warpx/bin/warpx.2d"}
    warpx3d: {image: $warpx_image, input: "inputs_3d", command: "/opt/warpx/bin/warpx.3d"}
    warpxrz: {image: $warpx_image, input: "inputs_rz", command: "/opt/warpx/bin/warpx.rz"}
    warpxrcylinder: {image: $warpx_image, input: "inputs_rcylinder", command: "/opt/warpx/bin/warpx.rcylinder"}
    warpxrsphere: {image: $warpx_image, input: "inputs_rsphere", command: "/opt/warpx/bin/warpx.rsphere"}
    warpx_picmi: {image: $warpx_image, input: "smoke.py", command: $WARPX_PYTHON}
  }

  # Check the complete selection before starting the first test.
  let targets = ($test_configs | columns | where {|name|
    $program == "all" or $name == $program or ($program == "warpx" and ($name | str starts-with "warpx"))
  })
  if ($targets | is-empty) {
    error make {msg: $"Unknown program: ($program)."}
  }
  let root = ($image_root | path expand)
  if $image_root == "" or $root == "/" or ($root | path type) != "dir" {
    error make {msg: $"Invalid image root: ($image_root)."}
  }
  let inputs = ($env.CURRENT_FILE | path dirname | path join "pic_test_inputs" | path expand)
  let tests = ($targets | each {|target|
    let cfg = ($test_configs | get $target)
    let image = ($root | path join $cfg.image)
    let input = ($inputs | path join $target $cfg.input)
    for file in [$image $input] {
      if ($file | path expand | path type) != "file" {
        error make {msg: $"Missing ($target) file: ($file)."}
      }
    }
    {target: $target, image: $image, input: $input, command: $cfg.command}
  })

  let engine = (select-engine)
  let mpi_env = 'export FI_PROVIDER_PATH="${FI_PROVIDER_PATH:-$I_MPI_ROOT/libfabric/lib/prov}"'
  for test in $tests {
    title "PIC image smoke test"
    field "Target" $test.target
    field "Mode" (if $dry_run { "dry-run" } else { "run" })
    field "Rule" "two steps with one and two MPI ranks, one thread per rank"
    field "Image" $test.image
    field "Input" $test.input

    for ranks in [1 2] {
      let run_dir = if $dry_run { "<temporary-directory>" } else { mktemp -d }
      let args = [exec --bind $"($run_dir):/work" --pwd /work $test.image]
      let cmd = (smoke-command $test $ranks)
      let shell_cmd = $"($mpi_env); export OMP_NUM_THREADS=1; ($cmd)"
      field "MPI" ($ranks | into string)
      field "Run dir" $run_dir
      field "Command" $"($engine) ($args | str join ' ') sh -c '($shell_cmd)'"

      if $dry_run {
        status "DRY-RUN" "No smoke test will be run."
        continue
      }
      try {
        cp $test.input $run_dir
        step $"[1/2] Running ($test.target)."
        ^$engine ...$args sh -c $shell_cmd
        if $env.LAST_EXIT_CODE != 0 {
          error make {msg: $"Program exited with code ($env.LAST_EXIT_CODE)."}
        }
        step "[2/2] Checking the final step and diagnostics."
        check-output $test.target $ranks $run_dir $engine $args
      } catch {|err|
        status "ERROR" $"Failed smoke-test files kept for review: ($run_dir)."
        error make {msg: (sentence $"Smoke test failed: ($err.msg)")}
      }
      clean-temp-dir $run_dir
      status "OK" $"Smoke test completed: ($test.target), MPI ranks: ($ranks)."
    }
  }
  status "OK" (if $dry_run { "Smoke-test dry run completed." } else { "Smoke testing completed." })
}

def smoke-command [test: record ranks: int] {
  let launch = $"mpirun -np ($ranks) ($test.command)"
  if ($test.target | str starts-with "epoch") {
    return ('printf ".\n" | ' + $launch)
  }

  # WarpX checks the product of numprocs against the MPI communicator size.
  let input = ($test.input | path basename)
  let options = match $test.target {
    "smilei" | "smilei_spin" => ""
    "warpx_picmi" => $" ($ranks)"
    "warpx2d" | "warpxrz" => $" warpx.numprocs=1 ($ranks)"
    "warpx3d" => $" warpx.numprocs=1 1 ($ranks)"
    _ => $" warpx.numprocs=($ranks)"
  }
  $"exec ($launch) ($input)($options)"
}

def check-output [target: string ranks: int run_dir: path engine: string args: list<string>] {
  cd $run_dir
  if ($target | str starts-with "epoch") {
    check-epoch $target $ranks
  } else if ($target | str starts-with "smilei") {
    check-smilei $target $ranks $engine $args
  } else {
    check-warpx $target $engine $args
  }
}

# SDF1 stores block count, header size, step and time at 68, 72, 76 and 80.
def check-epoch [target: string ranks: int] {
  let sdf = (glob *.sdf | sort | last)
  let header = (open --raw $sdf | into binary)
  let time = (^od -An -j80 -N8 -tf8 $sdf | str trim | into float)
  # SDF1 stores the CPU split count per axis. Each split adds one partition.
  let cpu = ($header | bytes index-of ("cpu_rank" | into binary))
  let dims = ($header | bytes at ($cpu + 48)..<($cpu + 52) | into int --endian little)
  let splits = $cpu - 16 + ($header | bytes at 72..<76 | into int --endian little) + 4
  if $cpu < 16 or $"epoch($dims)d" != $target {
    error make {msg: "Missing or invalid EPOCH CPU decomposition."}
  }
  let size = (0..<$dims | each {|axis|
    let pos = $splits + 4 * $axis
    ($header | bytes at $pos..<($pos + 4) | into int --endian little) + 1
  } | math product)
  if $size != $ranks or (
    ($header | bytes at 0..<4) != 0x[53 44 46 31] or
    ($header | bytes at 68..<72 | into int --endian little) < 1 or
    ($header | bytes at 76..<80 | into int --endian little) != 2 or
    not (finite $time) or ($time * 1e15) <= 0
  ) {
    error make {msg: "Unexpected EPOCH MPI size or invalid final SDF."}
  }
}

def check-smilei [target: string ranks: int engine: string args: list<string>] {
  let scalars = (open --raw scalars.txt | lines | where {|line| not ($line | str starts-with "#") }
    | each {|line| $line | str trim | split row -r '\s+' | into float })
  if ($"smilei_mpi_size = ($ranks)" not-in (open --raw smilei.py | lines)) or (
    ($scalars | length) != 3 or $scalars.0.0 != 0 or $scalars.1.0 <= 0 or
    (($scalars.2.0 / $scalars.1.0 - 2) | math abs) > 1e-6 or
    not ($scalars | all {|row| (finite $row.0) and (finite $row.1) })
  ) {
    error make {msg: "Unexpected Smilei MPI size or invalid time and Utot values."}
  }
  let spin = $target == "smilei_spin"
  let file = if $spin { "TrackParticlesDisordered_e_spin.h5" } else { "Fields0.h5" }
  let fields = if $spin { ["spin/x" "spin/y" "spin/z" "momentum/x"] } else { ["Ey"] }
  # Only the Spin checkout pads iteration names to ten digits.
  let group = if $spin { "/data/0000000002/particles/e_spin" } else { "/data/2" }
  let datasets = ($fields | each {|name| ["-d" $"($group)/($name)"] } | flatten)
  let result = (^$engine ...$args /opt/.local/program/hdf5/bin/h5dump -y --onlyattr=0 ...$datasets $file | complete)
  let data = ($result.stdout | parse -r 'DATA\s*\{(?<values>[^}]*)\}')
  if $result.exit_code != 0 or ($data | length) != ($fields | length) or not ($data | all {|dataset|
    let values = ($dataset.values | str trim | split row -r ',\s*' | into float)
    ($values | is-not-empty) and ($values | all {|x| finite $x })
  }) {
    error make {msg: $"Invalid step 2 data in ($file). ($result.stderr)"}
  }
}

def check-warpx [target: string engine: string args: list<string>] {
  let counts = (open --raw diags/reducedfiles/counts.txt | lines | last | str trim | split row -r '\s+' | into float)
  if $counts.0 != 2 or ($counts.1 * 1e15) <= 0 or $counts.2 <= 0 or (
    not ($counts | all {|x| finite $x }) or
    ($target not-in [warpxrcylinder warpxrsphere] and (($counts.1 * 1e9 - 4) | math abs) > 1e-6)
  ) {
    error make {msg: "Invalid WarpX step, time or particle count."}
  }
  if $target == "warpx2d" {
    ^$engine ...$args $WARPX_PYTHON -I -c 'import numpy as np, openpmd_api as io
s = io.Series("diags/openpmd_%T.h5", io.Access.read_only)
bz = s.iterations[2].meshes["B"]["z"].load_chunk()
s.flush()
s.close()
if bz.shape != (16, 16) or not np.isfinite(bz).all():
    raise SystemExit("Invalid step 2 Bz field.")'
    if $env.LAST_EXIT_CODE != 0 {
      error make {msg: "WarpX openPMD HDF5 readback failed."}
    }
  }
}

# Both infinities and NaN produce NaN when subtracted from themselves.
def finite [value: float] {
  ($value - $value) == 0.0
}
