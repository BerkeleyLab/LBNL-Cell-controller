import logging
import math
import os
import random
from collections import deque
from dataclasses import dataclass
from typing import Deque, List, Optional, Tuple

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import (
    NextTimeStep,
    ReadOnly,
    RisingEdge,
    ClockCycles
)
from cocotb.utils import get_sim_time

SRC_PERIOD_NS = 8
DST_PERIOD_NS = 10

MAX_WAIT_CYCLES = 64

MAX_LATENCY_NS = 4*DST_PERIOD_NS + 4*SRC_PERIOD_NS
SHAPE_TOLERANCE_NS = DST_PERIOD_NS


@dataclass(frozen=True)
class Config:
    seed: int
    random_iters: int
    num_trig: int

    @classmethod
    def from_environment(cls):
        config = cls(
            seed=int(os.getenv("SEED", "0x51A72026"), 0),
            random_iters=int(os.getenv("RANDOM_ITERS", "20"), 0),
            num_trig=int(os.getenv("NUM_TRIG", "8"), 0),
        )

        assert config.random_iters > 0, "RANDOM_ITERS must be greater than zero"
        assert config.num_trig > 0, "NUM_TRIG must be greater than zero"

        return config


@dataclass(frozen=True)
class ExpectedResult:
    trig_out: Tuple[int, ...]
    label: str
    time_ns: float


def unsigned_limits(width: int) -> int:
    """Return maximum value an unsigned value of width bits."""
    return (1 << width) - 1


def to_tuple(num: int, target_len: int) -> Tuple[int, ...]:
    """Bit tuple, MSB first: tup[0] is bit target_len-1."""
    tup = tuple(map(int, f"{num:0{target_len}b}"))

    assert len(tup) == target_len, (
        f"Generated tuple not equal to {target_len}"
    )

    return tup


def to_integer(tup: Tuple[int, ...]) -> int:
    return int("".join(map(str, tup)), 2)


class PulseShapeChecker:
    """Compare the high and low times of every bit at the input and output.
	Must be within the SHAPE_TOLERANCE value
    """

    def __init__(self, num_trig: int):
        self.num_trig = num_trig
        self.enabled = False
        self.checked = 0
        self.max_error_ns = 0.0
        self._last_in: List[Optional[float]] = [None] * num_trig
        self._last_out: List[Optional[float]] = [None] * num_trig

    def reset(self) -> None:
        self._last_in = [None] * self.num_trig
        self._last_out = [None] * self.num_trig

    def check(self, old: Tuple[int, ...], new: Tuple[int, ...],
              in_time_ns: float, out_time_ns: float, label: str) -> None:
        """Called for each matched change: old -> new, input and output times."""
        for pos, (a, b) in enumerate(zip(old, new)):
            if a == b:
                continue
            bit = self.num_trig - 1 - pos
            prev_in, prev_out = self._last_in[pos], self._last_out[pos]
            if self.enabled and prev_in is not None and prev_out is not None:
                in_width = in_time_ns - prev_in
                out_width = out_time_ns - prev_out
                err = abs(out_width - in_width)
                self.max_error_ns = max(self.max_error_ns, err)
                level = "high" if a else "low"
                assert err <= SHAPE_TOLERANCE_NS, (
                    f"{label}: bit {bit} {level} time is {out_width} ns at the output "
                    f"vs {in_width} ns at the input (error {err} ns > "
                    f"{SHAPE_TOLERANCE_NS} ns)"
                )
                self.checked += 1
            self._last_in[pos] = in_time_ns
            self._last_out[pos] = out_time_ns


class TrigCDCScoreboard:
    """Reference model for trigger_cdc pipeline.
    We check if the pusle shape is the same on the output
    """

    def __init__(self, dut, config: Config):
        self.dut = dut
        self.config = config
        self.checked = 0
        self.max_latency_ns = 0.0
        self.shape = PulseShapeChecker(config.num_trig)

        # Queue of expected changes
        self._expected: Deque[ExpectedResult] = deque()
        self._last_expected = to_tuple(0, config.num_trig)
        self._last_output = to_tuple(0, config.num_trig)

    def add_expected(
        self,
        trig_in: Tuple[int, ...],
        label: str,
        time_ns: float,
    ) -> None:
        """Queue changes"""
        assert len(trig_in) == self.config.num_trig

        if trig_in == self._last_expected:
            return
        self._last_expected = trig_in
        self._expected.append(ExpectedResult(trig_in, label, time_ns))

    def check_output(self, actual: Tuple[int, ...], time_ns: float) -> None:
        """Called by the monitor each time dst_trig changes."""
        assert self._expected, (
            f"Scoreboard underflow: unexpected output change to "
            f"0x{to_integer(actual):X} at {time_ns} ns"
        )

        expected = self._expected.popleft()

        errors = []
        for pos, (actual_value, expected_value) in enumerate(
            zip(actual, expected.trig_out)
        ):
            if actual_value != expected_value:
                errors.append(
                    f"bit {self.config.num_trig - 1 - pos}: "
                    f"expected {expected_value}, got {actual_value}"
                )

        assert not errors, f"{expected.label}: " + "; ".join(errors)

        latency = time_ns - expected.time_ns
        self.max_latency_ns = max(self.max_latency_ns, latency)
        assert latency <= MAX_LATENCY_NS, (
            f"{expected.label}: latency {latency} ns > {MAX_LATENCY_NS} ns"
        )

        self.shape.check(self._last_output, actual, expected.time_ns, time_ns,
                         expected.label)
        self._last_output = actual
        self.checked += 1

    @property
    def pending(self) -> int:
        return len(self._expected)


class TB:
    def __init__(self, dut, config: Config):
        dut._log.setLevel(logging.INFO)
        self.dut = dut
        self.config = config
        self.rng = random.Random(config.seed)
        self.scoreboard = TrigCDCScoreboard(dut, config)

        self.dut.rst_a.value = 0
        self.dut.src_trig.value = 0

        cocotb.start_soon(Clock(dut.src_clk, SRC_PERIOD_NS, unit="ns").start())
        cocotb.start_soon(Clock(dut.dst_clk, DST_PERIOD_NS, unit="ns").start())
        self.monitor_task = cocotb.start_soon(self._monitor_task())

    async def _monitor_task(self) -> None:
        """Report and check changes."""
        last = to_tuple(0, self.config.num_trig)
        while True:
            await RisingEdge(self.dut.dst_clk)
            await ReadOnly()

            actual = to_tuple(self.dut.dst_trig.value.to_unsigned(), self.config.num_trig)
            if actual == last:
                continue

            self.scoreboard.check_output(actual, get_sim_time(unit="ns"))
            last = actual

    def _check_background_tasks(self):
        tasks = (
            ("monitor task", self.monitor_task),
        )

        for name, task in tasks:
            if task.done():
                try:
                    task.result()
                except Exception as exc:
                    raise AssertionError(f"FAIL: {name} failed: {exc}") from exc

                raise AssertionError(f"FAIL: {name} stopped unexpectedly")

    async def drive_sample(
        self,
        trig_in: Tuple[int, ...],
        label: str,
        hold_cycles: int = 1,
    ) -> None:
        """Drive one operation"""

        self.scoreboard.add_expected(trig_in, label, get_sim_time(unit="ns"))
        self.dut.src_trig.value = to_integer(trig_in)

        for _ in range(hold_cycles):
            await RisingEdge(self.dut.src_clk)
            self._check_background_tasks()

    async def start_test(self, name):
        self.dut._log.info(f"--- Starting {name} ---")

        await RisingEdge(self.dut.src_clk)
        await self.drive_sample(to_tuple(0, self.config.num_trig), f"{name}: return to zero", 2)
        await self.wait_for_drain(MAX_WAIT_CYCLES)

    async def wait_for_drain(self, max_cycles):
        for _ in range(max_cycles):
            await RisingEdge(self.dut.src_clk)
            await ReadOnly()

            self._check_background_tasks()

            if not self.scoreboard.pending:
                await NextTimeStep()
                return

        assert False, (
            f"Scoreboard: {self.scoreboard.pending} changes still pending after "
            f"{max_cycles} cycles"
        )

    def constrained_unsigned(self, width: int) -> int:
        """Generate legal unsigned data with extra weight on useful boundaries."""

        maximum = unsigned_limits(width)
        boundary_values = (0, 1, maximum - 1, maximum)

        # Half of the samples target a boundary; the other half cover the
        # complete legal input range uniformly.
        if self.rng.randrange(2):
            return self.rng.choice(boundary_values)
        return self.rng.randint(0, maximum)


async def do_pseudo_random_constrained_test(tb: TB) -> None:
    """Random vectors held 1..4 src cycles."""

    await tb.start_test("Pseudo-Random Constrained Test")
    tb.scoreboard.shape.enabled = False

    for iteration in range(tb.config.random_iters):
        trig_in = to_tuple(
            tb.constrained_unsigned(tb.config.num_trig),
            tb.config.num_trig
        )
        hold = 1 if tb.rng.randrange(2) else tb.rng.randint(2, 4)
        await tb.drive_sample(
            trig_in,
            f"pseudo-random vector {iteration}",
            hold,
        )

    await tb.wait_for_drain(MAX_WAIT_CYCLES)


async def do_pulse_shape_test(tb: TB) -> None:
    """Pulses and gaps of random widths."""

    await tb.start_test("Pulse Shape Test")
    tb.scoreboard.shape.reset()
    tb.scoreboard.shape.enabled = True

    min_hold = math.ceil(2 * DST_PERIOD_NS / SRC_PERIOD_NS) + 1
    for iteration in range(tb.config.random_iters):
        trig_in = to_tuple(
            tb.constrained_unsigned(tb.config.num_trig),
            tb.config.num_trig
        )
        hold = tb.rng.randint(min_hold, 8 * min_hold)
        await tb.drive_sample(
            trig_in,
            f"pulse-shape vector {iteration}",
            hold,
        )

    await tb.wait_for_drain(MAX_WAIT_CYCLES)
    tb.scoreboard.shape.enabled = False


@cocotb.test(timeout_time=2, timeout_unit="ms")
async def execute_normal_tests(dut):
    config = Config.from_environment()
    tb = TB(dut, config)

    dut._log.info(f"Regression seed: 0x{config.seed:X}")
    dut._log.info(f"Pseudo-random constrained iterations: {config.random_iters}")
    dut._log.info(
        f"NUM_TRIG={config.num_trig}"
    )

    await ClockCycles(tb.dut.src_clk, 8)
    await ClockCycles(tb.dut.dst_clk, 8)

    await do_pseudo_random_constrained_test(tb)
    await do_pulse_shape_test(tb)

    assert tb.scoreboard.pending == 0
    dut._log.info(
        "--- All trigger_cdc tests complete: %d changes checked, %d pulse "
        "widths checked, max width error %.1f ns, max latency %.1f ns ---",
        tb.scoreboard.checked,
        tb.scoreboard.shape.checked,
        tb.scoreboard.shape.max_error_ns,
        tb.scoreboard.max_latency_ns,
    )
