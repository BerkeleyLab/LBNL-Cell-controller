import os
from pathlib import Path

from cocotb_tools.runner import get_runner

THIS_PATH = Path(__file__).resolve().parent
MODULES_PATH = THIS_PATH / ".."
BEDROCK_PATH = THIS_PATH / ".." / ".." / "submodules" / "bedrock"
BEDORCK_DSP_PATH = BEDROCK_PATH / "dsp"

NUM_TRIG   = 8

VERILATOR_COMPILE_ARGS = [
    "--timing",
    "-Wno-width",
    "-Wno-pinmissing",
    "-Wno-UNOPTFLAT",
    "-trace",
    "-trace-fst",
    "-trace-structs",
]

VERILATOR_SIM_ARGS = [
    "-Wno-width",
    "-Wno-pinmissing",
    "-Wno-UNOPTFLAT",
    "-trace",
    "-trace-fst",
    "-trace-structs",
]

def run_test(
    *,
    num_trig,
    testcase,
    build_name,
):
    sim = os.getenv("SIM", "verilator")

    sources = [
        BEDORCK_DSP_PATH / "fifo_2c.v",
        BEDORCK_DSP_PATH / "dpram.v",
        MODULES_PATH / "trigger_cdc.sv",
        MODULES_PATH / "rst_sync.sv",
    ]

    build_dir = THIS_PATH / "sim_build" / build_name

    runner = get_runner(sim)

    runner.build(
        sources=sources,
        hdl_toplevel="trigger_cdc",
        parameters={
            "NUM_TRIG": num_trig,
        },
        build_dir=build_dir,
        build_args=VERILATOR_COMPILE_ARGS,
        always=True,
        waves=True,
    )

    runner.test(
        hdl_toplevel="trigger_cdc",
        test_module="trigger_cdc_test",
        testcase=testcase,
        build_dir=build_dir,
        elab_args=VERILATOR_SIM_ARGS,
        test_args=VERILATOR_SIM_ARGS,
        extra_env={
            # Keep Python scoreboard geometry identical to HDL.
            "NUM_TRIG": str(num_trig),
            "SEED": os.getenv("SEED", "0x51A72026"),
            "RANDOM_ITERS": os.getenv("RANDOM_ITERS", "20"),
        },
        waves=True,
    )

def test_trig_cdc():
    run_test(
        num_trig=NUM_TRIG,
        testcase="execute_normal_tests",
        build_name="trigger_cdc",
    )

if __name__ == "__main__":
    test_trig_cdc()
