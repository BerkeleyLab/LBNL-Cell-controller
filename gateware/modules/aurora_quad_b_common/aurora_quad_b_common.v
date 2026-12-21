// -----------------------------------------------------------------------------
// GTXE2_COMMON (QPLL) for the GTX quad. Aurora 64B66B, 8.0 Gbps, 125 MHz reference clock:
//   VCO = 125 MHz * 64 / 1 = 8.0 GHz (lower band), RXOUT_DIV = TXOUT_DIV = 1
// -----------------------------------------------------------------------------
module aurora_quad_b_common #(
    parameter SIM_RESET_SPEEDUP = "TRUE",
    // power-on QPLL reset, in init_clk cycles
    parameter POR_CYCLES        = 512
)(
    (* X_INTERFACE_IGNORE = "true" *) input  wire gt_refclk_in,
    (* X_INTERFACE_IGNORE = "true" *) input  wire init_clk_in,
    (* X_INTERFACE_IGNORE = "true" *) input  wire qpll_reset_in,
    (* X_INTERFACE_IGNORE = "true" *) output wire gt_qpllclk_out,
    (* X_INTERFACE_IGNORE = "true" *) output wire gt_qpllrefclk_out,
    (* X_INTERFACE_IGNORE = "true" *) output wire gt_qplllock_out,
    (* X_INTERFACE_IGNORE = "true" *) output wire gt_qpllrefclklost_out
);

// -------------------------------------------------------------------------
// QPLL reset: power-on pulse after configuration, plus the shared GT reset
// from aurora_64b66b_0 (synchronized into init_clk).
// -------------------------------------------------------------------------
(* ASYNC_REG = "TRUE" *) reg [1:0] rst_sync = 2'b11;
always @(posedge init_clk_in) begin
    rst_sync <= {rst_sync[0], qpll_reset_in};
end

reg [9:0] por_cnt = 10'd0;
reg       por_rst = 1'b1;
always @(posedge init_clk_in) begin
    if (por_cnt != POR_CYCLES) begin   // POR_CYCLES must be < 1024
        por_cnt <= por_cnt + 10'd1;
        por_rst <= 1'b1;
    end else
    begin
        por_rst <= 1'b0;
    end
end

reg qpll_reset = 1'b1;
always @(posedge init_clk_in) begin
    qpll_reset <= por_rst | rst_sync[1];
end

// -------------------------------------------------------------------------
// GTXE2_COMMON. From the example design
// -------------------------------------------------------------------------
GTXE2_COMMON #(
    .SIM_RESET_SPEEDUP        (SIM_RESET_SPEEDUP),
    .SIM_QPLLREFCLK_SEL       (3'b001),
    .SIM_VERSION              ("4.0"),
    .BIAS_CFG                 (64'h0000040000001000),
    .COMMON_CFG               (32'h00000000),
    .QPLL_CFG                 (27'h06801C1),     // lower VCO band
    .QPLL_CLKOUT_CFG          (4'b0000),
    .QPLL_COARSE_FREQ_OVRD    (6'b010000),
    .QPLL_COARSE_FREQ_OVRD_EN (1'b0),
    .QPLL_CP                  (10'b0000011111),
    .QPLL_CP_MONITOR_EN       (1'b0),
    .QPLL_DMONITOR_SEL        (1'b0),
    .QPLL_FBDIV               (10'b0011100000),  // N = 64
    .QPLL_FBDIV_MONITOR_EN    (1'b0),
    .QPLL_FBDIV_RATIO         (1'b1),
    .QPLL_INIT_CFG            (24'h000006),
    .QPLL_LOCK_CFG            (16'h21E8),
    .QPLL_LPF                 (4'b1111),
    .QPLL_REFCLK_DIV          (1)                // M = 1
) gtxe2_common_i (
    .DRPADDR          (8'h00),
    .DRPCLK           (1'b0),
    .DRPDI            (16'h0000),
    .DRPDO            (),
    .DRPEN            (1'b0),
    .DRPRDY           (),
    .DRPWE            (1'b0),

    .GTGREFCLK        (1'b0),
    .GTNORTHREFCLK0   (1'b0),
    .GTNORTHREFCLK1   (1'b0),
    .GTREFCLK0        (gt_refclk_in),
    .GTREFCLK1        (1'b0),
    .GTSOUTHREFCLK0   (1'b0),
    .GTSOUTHREFCLK1   (1'b0),
    .QPLLREFCLKSEL    (3'b001),          // GTREFCLK0

    .QPLLOUTCLK       (gt_qpllclk_out),
    .QPLLOUTREFCLK    (gt_qpllrefclk_out),
    .QPLLLOCK         (gt_qplllock_out),
    .QPLLFBCLKLOST    (),
    .QPLLREFCLKLOST   (gt_qpllrefclklost_out),
    .REFCLKOUTMONITOR (),
    .QPLLDMONITOR     (),

    .QPLLLOCKDETCLK   (init_clk_in),
    .QPLLLOCKEN       (1'b1),
    .QPLLOUTRESET     (1'b0),
    .QPLLPD           (1'b0),
    .QPLLRESET        (qpll_reset),
    .QPLLRSVD1        (16'b0000000000000000),
    .QPLLRSVD2        (5'b11111),

    .BGBYPASSB        (1'b1),
    .BGMONITORENB     (1'b1),
    .BGPDB            (1'b1),
    .BGRCALOVRD       (5'b11111),
    .PMARSVD          (8'b00000000),
    .RCALENB          (1'b1)
);

endmodule
