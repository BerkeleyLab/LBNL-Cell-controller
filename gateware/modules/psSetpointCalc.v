// Serialize outputs then apply proportional gain, integrator gain,
// clipping, offset, supply clipping,
// type conversion and scaling to produce AXI stream of floaing-point power
// supply setpoints (in Amperes).
// Assumes that din values remain stable for at least RESULT_COUNT+2 cycles
// after dinToggle changes state.
// No back pressure allowed on outgoing setpoints.

module psSetpointCalc #(
    parameter SOFT_START_STEPS = 1024,
    parameter RESULT_COUNT     = 24,
    parameter DIN_WIDTH        = 26,
    parameter DBUS_WIDTH       = 32,
    parameter FLOAT_WIDTH      = 32,
    parameter SIMULATION       = "FALSE",
    parameter RESULT_COUNT_WIDTH = RESULT_COUNT == 1 ? 1 : $clog2(RESULT_COUNT),
    // Don't change these unless you know what you are doing
    parameter SOFT_START_FACTOR_WIDTH = 16,
    // Output most negative value: -2^(CLIPPED_SETPOINT_WIDTH-10-1) mA
    parameter SETPOINT_WIDTH   = 28
    ) (
    input clk,
    input fofbEnabled,

    input                          kpWriteStrobe,
    input                          kiWriteStrobe,
    input                          kpClipWriteStrobe,
    input                          kiClipWriteStrobe,
    input                          accClipWriteStrobe,
    input                          accCfgWriteStrobe,
    input                          psOffsetWriteStrobe,
    input                          psClipWriteStrobe,
    input [RESULT_COUNT_WIDTH-1:0] writeAddress,
    input         [DBUS_WIDTH-1:0] writeData,

    input                              dinToggle,
    input [RESULT_COUNT*DIN_WIDTH-1:0] din,

    output wire                   SETPOINT_TVALID,
    output wire                   SETPOINT_TLAST,
    output wire [FLOAT_WIDTH-1:0] SETPOINT_TDATA);

// Kp
localparam integer KP_WIDTH = 22;
localparam integer KP_INTEGER_WIDTH = 4;   // KP range [0, 16)
localparam integer KP_TERM_WIDTH = DIN_WIDTH + KP_INTEGER_WIDTH; // 26 + 4 = 30

// Ki
localparam integer KI_WIDTH = 22;
localparam integer KI_INTEGER_WIDTH = 4;   // KI range [0, 16)
localparam integer KI_TERM_WIDTH = DIN_WIDTH + KI_INTEGER_WIDTH;

// One but extra to detect over/underflow
localparam UNCLIPPED_SETPOINT_WIDTH = SETPOINT_WIDTH + 1;

// Startup + KP/KI extraction
// Soft KP/KI adjustment
// KP/KI multiplication
// KP/KI term clipping
// KP term delay / KI term accumulation
// KP term delay 2 / Accumulator clipping
// KP term + KI term
// KP term + KI term saturation
// Offset addition
// Offset clipping
localparam ACTIVE_K_LOAD_CHANNEL_IDX = 0;
localparam ACTIVE_K_ADJUST_IDX = 1;
localparam ACTIVE_K_MULT_IDX = 2;
localparam ACTIVE_K_CLIP_IDX = 3;
localparam ACTIVE_K_ACC_IDX = 4;
localparam ACTIVE_KP_DELAY_1_IDX = ACTIVE_K_ACC_IDX;
localparam ACTIVE_K_ACC_CLIP_IDX = 5;
localparam ACTIVE_KP_DELAY_2_IDX = ACTIVE_K_ACC_CLIP_IDX;
localparam ACTIVE_K_TERM_SUM_IDX = 6;
localparam ACTIVE_K_TERM_SAT_IDX = 7;
localparam ACTIVE_OFFSET_SUM_IDX = 8;
localparam ACTIVE_OFFSET_CLIP_IDX = 9;
localparam ACTIVE_MSB = 10;
reg [ACTIVE_MSB:0] active = 0;

// Coefficient read addresses
reg [RESULT_COUNT_WIDTH-1:0] KChannelIndex,
                             dinMuxChannelIndex,
                             ffbClipChannelIndex,
                             ffbTermChannelIndex,
                             accChannelIndex,
                             accClipChannelIndex,
                             fwdChannelIndex,
                             fwdSatChannelIndex,
                             psClipChannelIndex;

/////////////////////////////////////////////////////////////////////////////
// State machine control
reg dinMatch = 0;
reg [RESULT_COUNT_WIDTH-1:0] channelsLeft;
always @(posedge clk) begin
    if (active[0]) begin
        channelsLeft <= channelsLeft - 1;
        KChannelIndex <= KChannelIndex + 1;
        if (channelsLeft == 0) begin
            active[0] <= 0;
        end
    end
    else if (dinMatch != dinToggle) begin
        KChannelIndex <= 0;
        dinMatch <= !dinMatch;
        channelsLeft<= RESULT_COUNT - 1;
        active[0] <= 1;
    end
    active[ACTIVE_MSB:1] <= active[ACTIVE_MSB-1:0];
    dinMuxChannelIndex   <= KChannelIndex;
    ffbClipChannelIndex  <= dinMuxChannelIndex;
    ffbTermChannelIndex  <= ffbClipChannelIndex;
    accChannelIndex      <= ffbTermChannelIndex;
    accClipChannelIndex  <= accChannelIndex;
    fwdChannelIndex      <= accClipChannelIndex;
    fwdSatChannelIndex   <= fwdChannelIndex;
    psClipChannelIndex   <= fwdSatChannelIndex;
end

/////////////////////////////////////////////////////////////////////////////
// Serialize outputs and apply kps/kis

wire activeStrobe = active[0] && !active[1];
wire signed [SETPOINT_WIDTH-1:0] ffbKpSetp;

errGain #(
    .K_WIDTH(KP_WIDTH),
    .K_INTEGER_WIDTH(KP_INTEGER_WIDTH),
    .DIN_WIDTH(DIN_WIDTH),
    .ERR_ADJUSTED_WIDTH(KP_TERM_WIDTH),
    .OUTPUT_WIDTH(SETPOINT_WIDTH),
    .SOFT_START_FACTOR_WIDTH(SOFT_START_FACTOR_WIDTH),
    .SOFT_START_STEPS(SOFT_START_STEPS),
    .RESULT_COUNT(RESULT_COUNT),
    .RESULT_COUNT_WIDTH(RESULT_COUNT_WIDTH),
    .BUS_WIDTH(DBUS_WIDTH)
) kpErrGain (
    .clk(clk),
    .rst(1'b0),

    .kWriteStrobe(kpWriteStrobe),
    .outClipWriteStrobe(kpClipWriteStrobe),
    .writeData(writeData),
    .writeAddress(writeAddress),

    .startStrobe(activeStrobe),
    .enable(fofbEnabled),

    .KChannelIndex(KChannelIndex),
    .dinMuxChannelIndex(dinMuxChannelIndex),
    .outClipChannelIndex(ffbClipChannelIndex),

    .din(din),
    .dout(ffbKpSetp)
);

wire signed [SETPOINT_WIDTH-1:0] ffbKiSetp;

errGain #(
    .K_WIDTH(KI_WIDTH),
    .K_INTEGER_WIDTH(KI_INTEGER_WIDTH),
    .DIN_WIDTH(DIN_WIDTH),
    .ERR_ADJUSTED_WIDTH(KI_TERM_WIDTH),
    .OUTPUT_WIDTH(SETPOINT_WIDTH),
    .SOFT_START_FACTOR_WIDTH(SOFT_START_FACTOR_WIDTH),
    .SOFT_START_STEPS(SOFT_START_STEPS),
    .RESULT_COUNT(RESULT_COUNT),
    .RESULT_COUNT_WIDTH(RESULT_COUNT_WIDTH),
    .BUS_WIDTH(DBUS_WIDTH)
) kiErrGain (
    .clk(clk),
    .rst(1'b0),

    .kWriteStrobe(kiWriteStrobe),
    .outClipWriteStrobe(kiClipWriteStrobe),
    .writeData(writeData),
    .writeAddress(writeAddress),

    .startStrobe(activeStrobe),
    .enable(fofbEnabled),

    .KChannelIndex(KChannelIndex),
    .dinMuxChannelIndex(dinMuxChannelIndex),
    .outClipChannelIndex(ffbClipChannelIndex),

    .din(din),
    .dout(ffbKiSetp)
);

/////////////////////////////////////////////////////////////////////////////
// Simple accumulator
// 1-bit extra to account for saturation
reg signed [UNCLIPPED_SETPOINT_WIDTH-1:0] acc [0:RESULT_COUNT-1];

integer i;
initial begin
    for (i = 0; i < RESULT_COUNT; i = i + 1) begin
        acc[i] = {UNCLIPPED_SETPOINT_WIDTH{1'b0}};
    end
end

reg accClr = 0, accFreeze = 0;
always @(posedge clk) begin
    // Self clearing accClr register
    accClr <= 0;

    if (accCfgWriteStrobe) begin
        accClr <= writeData[0];
        accFreeze <= writeData[1];
    end
end

reg signed [SETPOINT_WIDTH-1:0] ffbKpSetp_d1 = 0;
reg signed [UNCLIPPED_SETPOINT_WIDTH-1:0] accSum = 0;

always @(posedge clk) begin
    if (accClr) begin
        accSum <= 0;
    end
    else if (accFreeze) begin
        accSum <= acc[accChannelIndex];
    end
    else begin
        accSum <= acc[accChannelIndex] + ffbKiSetp;
    end

    // Match KP term latency to KI accumulator term
    ffbKpSetp_d1 <= ffbKpSetp;
end

// Prepare the acc clip ahead of time
wire [RESULT_COUNT_WIDTH-1:0] accClipLevelChannelIndex = accChannelIndex;

/////////////////////////////////////////////////////////////////////////////
// Clip accumulator output
reg signed [SETPOINT_WIDTH-1:0] accClipLevels [0:RESULT_COUNT-1], accClipLevelQ;
reg signed [SETPOINT_WIDTH-1:0] ffbKpSetp_d2 = 0;

always @(posedge clk) begin
    accClipLevelQ <= accClipLevels[accClipLevelChannelIndex];
    if (accClipWriteStrobe) begin
        accClipLevels[writeAddress] <= writeData[SETPOINT_WIDTH-1:0];
    end

    if (accClr) begin
        for (i = 0; i < RESULT_COUNT; i = i + 1) begin
            acc[i] <= {UNCLIPPED_SETPOINT_WIDTH{1'b0}};
        end
    end
    // We only accumulate if data is valid
    else if (active[ACTIVE_K_ACC_CLIP_IDX]) begin
        if (accSum > accClipLevelQ) begin
            acc[accClipChannelIndex] <= accClipLevelQ;
        end
        else if (accSum < -accClipLevelQ) begin
            acc[accClipChannelIndex] <= -accClipLevelQ;
        end
        else begin
            acc[accClipChannelIndex] <= accSum;
        end
    end

    // Match KP term latency to KI clipping term
    ffbKpSetp_d2 <= ffbKpSetp_d1;
end

/////////////////////////////////////////////////////////////////////////////
// Get controller setpoint, saturate if needed
reg signed [UNCLIPPED_SETPOINT_WIDTH-1:0] fwdSetp = 0;
reg signed [SETPOINT_WIDTH-1:0] fwdSatSetp = 0;

`define SAT(x,old,new) ((~|x[old:new] | &x[old:new]) ? x[new:0] : {x[old],{new{~x[old]}}})

always @(posedge clk) begin
    fwdSetp <= acc[fwdChannelIndex] + ffbKpSetp_d2;
    fwdSatSetp <= `SAT(fwdSetp, UNCLIPPED_SETPOINT_WIDTH-1, SETPOINT_WIDTH-1);
end

`undef SAT

// Prepare the offset ahead of time
wire [RESULT_COUNT_WIDTH-1:0] psOffsetChannelIndex = fwdSatChannelIndex;

/////////////////////////////////////////////////////////////////////////////
// Merge fast and slow orbit feedback terms
reg signed [SETPOINT_WIDTH-1:0] psOffsets [0:RESULT_COUNT-1], psOffsetQ = 0;
reg signed [UNCLIPPED_SETPOINT_WIDTH-1:0] unclippedSetpoint = 0;
always @(posedge clk) begin
    psOffsetQ <= psOffsets[psOffsetChannelIndex];
    if (psOffsetWriteStrobe) begin
        psOffsets[writeAddress] <= writeData[SETPOINT_WIDTH-1:0];
    end
    unclippedSetpoint <= psOffsetQ + fwdSatSetp;
end

/////////////////////////////////////////////////////////////////////////////
// Clip to supply limits
reg signed [SETPOINT_WIDTH-1:0] psClipLevels [0:RESULT_COUNT-1], psClipLevelQ = 0;
reg signed [SETPOINT_WIDTH-1:0] psClippedSetpoint = 0;
always @(posedge clk) begin
    psClipLevelQ <= psClipLevels[psClipChannelIndex];
    if (psClipWriteStrobe) begin
        psClipLevels[writeAddress] <= writeData[SETPOINT_WIDTH-1:0];
    end
    if (unclippedSetpoint > psClipLevelQ) begin
        psClippedSetpoint <= psClipLevelQ;
    end
    else if (unclippedSetpoint < -psClipLevelQ) begin
        psClippedSetpoint <= -psClipLevelQ;
    end
    else begin
        psClippedSetpoint <= unclippedSetpoint[SETPOINT_WIDTH-1:0];
    end
end

/////////////////////////////////////////////////////////////////////////////
// Convert to floating point
localparam AXI_PAD_WIDTH = 8 - (SETPOINT_WIDTH % 8);
wire intClippedTVALID = active[ACTIVE_MSB];
wire intClippedTLAST = active[ACTIVE_MSB] && !active[ACTIVE_MSB-1];
wire floatClippedTVALID, floatClippedTLAST;
wire [FLOAT_WIDTH-1:0] floatClippedTDATA;
`ifdef SIMULATE
psSetpointCalcFixToFloatDummy psSetpointCalcFixToFloat (
    .aclk(clk),
    .s_axis_a_tvalid(intClippedTVALID),
    .s_axis_a_tlast(intClippedTLAST),
    .s_axis_a_tdata({{AXI_PAD_WIDTH{1'bx}}, psClippedSetpoint}),
    .m_axis_result_tvalid(floatClippedTVALID),
    .m_axis_result_tlast(floatClippedTLAST),
    .m_axis_result_tdata(floatClippedTDATA));
`else
psSetpointCalcFixToFloat psSetpointCalcFixToFloat (
    .aclk(clk),
    .s_axis_a_tvalid(intClippedTVALID),
    .s_axis_a_tlast(intClippedTLAST),
    .s_axis_a_tdata({{AXI_PAD_WIDTH{1'bx}}, psClippedSetpoint}),
    .m_axis_result_tvalid(floatClippedTVALID),
    .m_axis_result_tlast(floatClippedTLAST),
    .m_axis_result_tdata(floatClippedTDATA));
`endif

/////////////////////////////////////////////////////////////////////////////
// Convert mA*2^-10 to A
`ifdef SIMULATE
psSetpointCalcConvertToAmpsDummy psSetpointCalcConvertToAmps (
    .aclk(clk),
    .s_axis_a_tvalid(floatClippedTVALID),
    .s_axis_a_tlast(floatClippedTLAST),
    .s_axis_a_tdata(floatClippedTDATA),
    .s_axis_b_tvalid(1'b1),
    .s_axis_b_tdata(32'h3583126f),   // 1.0 / (1000 * 1024)
    .m_axis_result_tvalid(SETPOINT_TVALID),
    .m_axis_result_tlast(SETPOINT_TLAST),
    .m_axis_result_tdata(SETPOINT_TDATA));
`else
psSetpointCalcConvertToAmps psSetpointCalcConvertToAmps (
    .aclk(clk),
    .s_axis_a_tvalid(floatClippedTVALID),
    .s_axis_a_tlast(floatClippedTLAST),
    .s_axis_a_tdata(floatClippedTDATA),
    .s_axis_b_tvalid(1'b1),
    .s_axis_b_tdata(32'h3583126f),   // 1.0 / (1000 * 1024)
    .m_axis_result_tvalid(SETPOINT_TVALID),
    .m_axis_result_tlast(SETPOINT_TLAST),
    .m_axis_result_tdata(SETPOINT_TDATA));
`endif

endmodule
