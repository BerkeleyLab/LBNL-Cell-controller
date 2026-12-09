// Apply gain to error with a soft start option and clip outputs
// Input is parallel and output is serial

`resetall
`default_nettype none

module errGain #(
    parameter int unsigned K_WIDTH = 22,
    parameter int unsigned K_INTEGER_WIDTH = 4,
    parameter int unsigned DIN_WIDTH = 26,
    parameter int unsigned ERR_ADJUSTED_WIDTH = DIN_WIDTH + K_INTEGER_WIDTH,
    parameter int unsigned OUTPUT_WIDTH = 28,
    parameter int unsigned SOFT_START_FACTOR_WIDTH = 16,
    parameter int unsigned SOFT_START_STEPS = 1024,
    parameter int unsigned RESULT_COUNT = 24,
    parameter int unsigned RESULT_COUNT_WIDTH = RESULT_COUNT == 1 ? 1 : $clog2(RESULT_COUNT),
    parameter int unsigned BUS_WIDTH = 32
) (
    input  wire logic                   clk,
    input  wire logic                   rst,

    input  wire logic                   kWriteStrobe,
    input  wire logic                   outClipWriteStrobe,
    input  wire logic [BUS_WIDTH-1:0]   writeData,
    input  wire logic [RESULT_COUNT_WIDTH-1:0]
                                        writeAddress,

    input  wire logic                   startStrobe,
    input  wire logic                   enable,

    input  wire logic [RESULT_COUNT_WIDTH-1:0]
                                        KChannelIndex,
    input  wire logic [RESULT_COUNT_WIDTH-1:0]
                                        dinMuxChannelIndex,
    input  wire logic [RESULT_COUNT_WIDTH-1:0]
                                        outClipChannelIndex,
    input  wire logic signed [RESULT_COUNT*DIN_WIDTH-1:0]
                                        din,
    output wire logic signed [ERR_ADJUSTED_WIDTH-1:0]
                                        errAdjust,
    output wire logic signed [OUTPUT_WIDTH-1:0]
                                        dout
);

/////////////////////////////////////////////////////////////////////////////
// Soft start/stop
localparam int unsigned UNITY_SOFT_START_FACTOR = {1'b1, {SOFT_START_FACTOR_WIDTH-1{1'b0}}};
localparam int unsigned SOFT_START_INCREMENT = UNITY_SOFT_START_FACTOR / SOFT_START_STEPS;

logic [SOFT_START_FACTOR_WIDTH-1:0] softStartFactor = '0;
logic signed [SOFT_START_FACTOR_WIDTH:0] signedSoftStartFactor;
assign signedSoftStartFactor = {1'b0, softStartFactor};

always_ff @(posedge clk) begin
    if (startStrobe) begin
        if (enable) begin
            if (softStartFactor >
                   (UNITY_SOFT_START_FACTOR - SOFT_START_INCREMENT)) begin
                softStartFactor <= UNITY_SOFT_START_FACTOR;
            end
            else begin
                softStartFactor <= softStartFactor + SOFT_START_INCREMENT;
            end
        end
        else begin
            if (softStartFactor < SOFT_START_INCREMENT) begin
                softStartFactor <= '0;
            end
            else begin
                softStartFactor <= softStartFactor - SOFT_START_INCREMENT;
            end
        end
    end
end

/////////////////////////////////////////////////////////////////////////////
// K factor gain

logic [K_WIDTH-1:0] ks [0:RESULT_COUNT-1];
logic [K_WIDTH-1:0] kQ = '0;

initial begin
    for (int i = 0; i < RESULT_COUNT; i++) begin
        ks[i] = '0;
    end
end

always_ff @(posedge clk) begin
    if (kWriteStrobe) begin
        ks[writeAddress] <= writeData[K_WIDTH-1:0];
    end
end

// DSP multipliers are signed so pad unsigned k with MSB=0.
logic signed [K_WIDTH:0] signedKQ;
assign signedKQ = { 1'b0, kQ };

logic signed [(K_WIDTH+SOFT_START_FACTOR_WIDTH+2)-1:0] adjustedKproduct = '0;
logic [K_WIDTH-1:0] adjustedK;
assign adjustedK = adjustedKproduct[SOFT_START_FACTOR_WIDTH-1+:K_WIDTH];

logic signed [K_WIDTH:0] signedAdjustedK;
assign signedAdjustedK = {1'b0, adjustedK};

logic signed [DIN_WIDTH-1:0] dinKMux = '0;

localparam int unsigned DIN_K_SCALED_WIDTH = DIN_WIDTH + K_WIDTH + 1;
logic signed [DIN_K_SCALED_WIDTH-1:0] dinKScaled = '0;

always_ff @(posedge clk) begin
    if (rst) begin
        kQ <= '0;
        adjustedKproduct <= '0;
        dinKMux <= '0;
        dinKScaled <= '0;
    end
    else begin
        kQ <= ks[KChannelIndex];
        adjustedKproduct <= signedKQ * signedSoftStartFactor;

        // Apply negative k since the dinKMux term is based on
        // feedback minus setpoint rather than the conventional
        // arrangement where the controller input (error signal)
        // is setpoint minus feedback.
        dinKMux <= din[dinMuxChannelIndex*DIN_WIDTH+:DIN_WIDTH];
        dinKScaled <= dinKMux * -signedAdjustedK;
    end
end

assign errAdjust = dinKScaled[K_WIDTH-K_INTEGER_WIDTH+:ERR_ADJUSTED_WIDTH];

/////////////////////////////////////////////////////////////////////////////
// Clip output

logic signed [OUTPUT_WIDTH-1:0] outTermClipped = '0;
logic signed [OUTPUT_WIDTH-1:0] outClipLevels [0:RESULT_COUNT-1];
logic signed [OUTPUT_WIDTH-1:0] outClipLevelQ = '0;

initial begin
    for (int i = 0; i < RESULT_COUNT; i++) begin
        outClipLevels[i] = '0;
    end
end

always_ff @(posedge clk) begin
    if (outClipWriteStrobe) begin
        outClipLevels[writeAddress] <= writeData[OUTPUT_WIDTH-1:0];
    end
end

always_ff @(posedge clk) begin
    if (rst) begin
        outClipLevelQ <= '0;
        outTermClipped <= '0;
    end
    else begin
        outClipLevelQ <= outClipLevels[outClipChannelIndex];

        if (errAdjust > outClipLevelQ) begin
            outTermClipped <= outClipLevelQ;
        end
        else if (errAdjust < -outClipLevelQ) begin
            outTermClipped <= -outClipLevelQ;
        end
        else begin
            outTermClipped <= errAdjust;
        end
    end
end

assign dout = outTermClipped;

endmodule

`resetall
