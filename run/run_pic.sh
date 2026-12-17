#!/usr/bin/env bash
set -Eeuo pipefail

color() {
  printf '\033[%sm%s\033[0m' "$1" "$2"
}

status_label() {
  case "$1" in
    OK) color 32 OK ;;
    ERROR) color 31 ERROR ;;
    *) printf '%s' "$1" ;;
  esac
}

status() {
  if [[ "$1" == "ERROR" ]]; then
    printf '[%s] %s\n' "$(status_label "$1")" "$2" >&2
  else
    printf '[%s] %s\n' "$(status_label "$1")" "$2"
  fi
}

field() {
  printf '%s: %s\n' "$1" "$2"
}

step() {
  printf '%s\n' "$1"
}

usage() {
  printf '%s\n' \
    "Usage: $0 <target> <input> [mpi_procs] [--image-root PATH]" \
    "" \
    "Run a PIC input locally inside the configured Apptainer image." \
    "" \
    "Targets:" \
    "  epoch1d      EPOCH 1D Generic build." \
    "  epoch2d      EPOCH 2D Generic build." \
    "  epoch3d      EPOCH 3D Generic build." \
    "  smilei       Smilei." \
    "  smilei_spin  Smilei-Spin." \
    "  warpx        WarpX Python/PICMI script." \
    "  warpx1d, warpx2d, warpx3d, warpxrz, warpxrcylinder, warpxrsphere" \
    "               WarpX native input for the selected geometry." \
    "" \
    "Arguments:" \
    "  input        EPOCH deck, Smilei namelist, or WarpX script or input file." \
    "               Only this file is staged. The target selects the executable." \
    "  mpi_procs    MPI process count. Default: 1." \
    "" \
    "Options:" \
    "  --image-root PATH   Use the PIC images under PATH (default: $IMAGE_ROOT)." \
    "  -h, --help          Show this help." \
    "" \
    "Examples:" \
    "  $0 epoch2d inputs/test.deck 8" \
    "  $0 smilei inputs/tst1d.py 8" \
    "  $0 warpx inputs/input.py 4" \
    "  $0 warpx2d inputs/inputs_2d 4 --image-root /path/to/images"
}

print_header() {
  echo ""
  color 36 "$DISPLAY_NAME run"
  echo ""
  field "Target" "$TARGET"
  field "Mode" "run"
  field "Rule" "$EXECUTABLE in Apptainer"
  field "Input" "$INPUT_PATH"
  field "Container" "$SIF_PATH"
  field "Output" "$RESULT_DIR"
  field "MPI" "$MPI_PROCS"
  echo ""
}

IMAGE_ROOT="/home/yuhanjin/Code_Program"
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ||
      ( $# -eq 2 && ( "$2" == "-h" || "$2" == "--help" ) ) ]]; then
  usage
  exit 0
fi

if [[ $# -lt 2 || $# -gt 5 ]]; then
  usage >&2
  exit 1
fi

TARGET="$1"
INPUT_ARG="$2"
shift 2
MPI_PROCS=1
if [[ $# -gt 0 && "$1" != "--image-root" ]]; then
  MPI_PROCS="$1"
  shift
fi
if [[ $# -gt 0 ]]; then
  if [[ $# -ne 2 || "$1" != "--image-root" || -z "${2:-}" ]]; then
    status ERROR "Expected --image-root PATH after the input and optional MPI count."
    exit 1
  fi
  IMAGE_ROOT="$2"
fi
if [[ ! "$MPI_PROCS" =~ ^[1-9][0-9]*$ ]]; then
  status ERROR "MPI process count must be a positive integer."
  exit 1
fi

case "$TARGET" in
  epoch1d|epoch2d|epoch3d)
    FAMILY="epoch"
    DIM="${TARGET#epoch}"
    DISPLAY_NAME="EPOCH ${DIM^^}"
    IMAGE="Epoch/Epoch${DIM}/epoch_${TARGET}.sif"
    EXECUTABLE="$TARGET"
    ;;
  smilei)
    FAMILY="smilei"
    DISPLAY_NAME="Smilei"
    IMAGE="Smilei/Smilei_v5_1/Smilei_v5_1.sif"
    EXECUTABLE="smilei"
    ;;
  smilei_spin)
    FAMILY="smilei"
    DISPLAY_NAME="Smilei-Spin"
    IMAGE="Smilei_Spin/Smilei_Spin_v2_2_New/Smilei_Spin.sif"
    EXECUTABLE="smilei"
    ;;
  warpx|warpx1d|warpx2d|warpx3d|warpxrz|warpxrcylinder|warpxrsphere)
    FAMILY="warpx"
    IMAGE="WarpX/WarpX_v26_12/WarpX_v26_12.sif"
    if [[ "$TARGET" == "warpx" ]]; then
      DISPLAY_NAME="WarpX PICMI"
      EXECUTABLE="/opt/conda/envs/warpx-cpu-intelmpi-dev/bin/python"
    else
      DIM="${TARGET#warpx}"
      DISPLAY_NAME="WarpX ${DIM^^}"
      EXECUTABLE="/opt/warpx/bin/warpx.$DIM"
    fi
    ;;
  *)
    status ERROR "Unknown target: $TARGET."
    usage >&2
    exit 1
    ;;
esac

if [[ ! -f "$INPUT_ARG" ]]; then
  status ERROR "Input file not found: $INPUT_ARG."
  exit 1
fi

INPUT_PATH=$(realpath -- "$INPUT_ARG")

if [[ ! -d "$IMAGE_ROOT" || "$IMAGE_ROOT" -ef / ]]; then
  status ERROR "Invalid image root: $IMAGE_ROOT."
  exit 1
fi

SIF_PATH="$(realpath -e -- "$IMAGE_ROOT")/$IMAGE"
if [[ ! -f "$SIF_PATH" ]]; then
  status ERROR "Container image not found: $SIF_PATH."
  exit 1
fi

if ! command -v apptainer >/dev/null 2>&1; then
  status ERROR "Apptainer is not available."
  exit 1
fi

INPUT_NAME="${INPUT_ARG##*/}"
INPUT_BASE="${INPUT_NAME%.*}"
TIMESTAMP=$(date "+%Y%m%d_%H%M%S")
RESULT_DIR="Results_${INPUT_BASE}_${TIMESTAMP}"

print_header

step "[1/2] Staging input."
if ! mkdir "$RESULT_DIR"; then
  status ERROR "Cannot create new result directory: $RESULT_DIR."
  exit 1
fi
cp -- "$INPUT_PATH" "$RESULT_DIR/$INPUT_NAME"

if [[ "$FAMILY" == "epoch" && "$INPUT_NAME" != "input.deck" ]]; then
  cp -- "$INPUT_PATH" "$RESULT_DIR/input.deck"
fi

cd "$RESULT_DIR"
RUN_PATH=$(pwd -P)
WORK_DIR="$RUN_PATH"
MPI_ENV='export FI_PROVIDER_PATH="${FI_PROVIDER_PATH:-$I_MPI_ROOT/libfabric/lib/prov}"'
RUN_CMD=("$EXECUTABLE")
if [[ "$MPI_PROCS" -gt 1 ]]; then
  RUN_CMD=(mpirun -np "$MPI_PROCS" "$EXECUTABLE")
fi
if [[ "$FAMILY" == "epoch" ]]; then
  WORK_DIR=/work
  LAUNCH='printf ".\n" | "$@"'
else
  RUN_CMD+=("./$INPUT_NAME")
  LAUNCH='exec "$@"'
fi

step "[2/2] Running $DISPLAY_NAME."
apptainer exec --bind "$RUN_PATH:$WORK_DIR" --pwd "$WORK_DIR" "$SIF_PATH" \
  sh -c "$MPI_ENV; $LAUNCH" sh "${RUN_CMD[@]}" || {
    result=$?
    status ERROR "$DISPLAY_NAME exited with status $result."
    exit "$result"
  }

status OK "Run completed. Output: $(pwd)"
