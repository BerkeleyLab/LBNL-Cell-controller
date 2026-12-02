//
// Multiply position deviations by inverse sensitivity matrix row(s).
//
// Matrix Multiplication Scaling
// =============================
// Coefficient waveform record element range is [-1,1) A/um.  Sent as a 32 bit
// integer so the coefficient matrix element least significant bit has
// the value 1/2^31 A/um.
// Position errors are in units of nm.
// Thus the least significant bit of the full width product is 1/2^31 mA.
// Multiplier is configured to discard least significant 16 bits of the product
// so the least significant bit of the accumulators is 1/2^15 mA.
// The least significant five bits of the accumulator are discarded so the
// least significant bit of the matrix multiplication result is 1/2^10 mA.
//
// Output Scaling
// ==============
// The is clipped to 26 bits so the full scale range is a a little more
// than +/-32.7 A.
//
module fofbCalc #(
    parameter RESULT_COUNT        = 1,
    parameter RESULT_WIDTH        = 26,
    parameter COEFFICIENT_WIDTH   = 32,
    parameter MATRIX_COLUMN_WIDTH = 9,
    parameter COEF_ROWS_WIDTH = RESULT_COUNT == 1 ? 1 : $clog2(RESULT_COUNT),
    parameter MATMUL_DEBUG    = "false") (
    input  wire                                  clk,

    input  wire                                  coefficientWriteStrobe,
    input  wire            [COEF_ROWS_WIDTH-1:0] coefficientWriteRow,
    input  wire                                  coefficientWritePlane,
    input  wire      [MATRIX_COLUMN_WIDTH-1:0] coefficientWriteColumn,
    input  wire          [COEFFICIENT_WIDTH-1:0] coefficientWriteValue,

    input  wire                                  fofbReadoutActive,
    input  wire                                  fofbReadoutValid,
    input  wire                                  fofbUseFakeData,
    output reg         [MATRIX_COLUMN_WIDTH-1:0] fofbDSPreadoutAddress,
    input  wire                           [31:0] fofbDSPreadoutX,
    input  wire                           [31:0] fofbDSPreadoutY,
    input  wire                           [31:0] fofbDSPreadoutS,

    // parallel ouput
    output reg                                   doutToggle = 0,
    output wire[(RESULT_COUNT*RESULT_WIDTH)-1:0] dout);

localparam XYDATA_WIDTH       = 25;
localparam PRODUCT_WIDTH      = XYDATA_WIDTH + COEFFICIENT_WIDTH - 16;
localparam PRODUCT_WIDEN      = MATRIX_COLUMN_WIDTH;
localparam ACCUMULATOR_WIDTH  = PRODUCT_WIDTH + PRODUCT_WIDEN;
localparam MATMUL_LSB_OFFSET  = 5;
localparam MULTIPLIER_LATENCY = 4;

///////////////////////////////////////////////////////////////////////////////
// Extract position values and saturate to desired width.
// Option of using fake data to check latency and such.
(*mark_debug=MATMUL_DEBUG*) wire signed [XYDATA_WIDTH-1:0] xNarrow, yNarrow;
reduceWidth #(.IWIDTH(32), .OWIDTH(XYDATA_WIDTH)) reduceX (.I(fofbDSPreadoutX),
                                                           .O(xNarrow));
reduceWidth #(.IWIDTH(32), .OWIDTH(XYDATA_WIDTH)) reduceY (.I(fofbDSPreadoutY),
                                                           .O(yNarrow));
(*mark_debug=MATMUL_DEBUG*) reg signed [XYDATA_WIDTH-1:0] xFake, yFake;
(*mark_debug=MATMUL_DEBUG*)wire signed [XYDATA_WIDTH-1:0] xVal, yVal;
assign xVal = fofbUseFakeData ? xFake : xNarrow;
assign yVal = fofbUseFakeData ? yFake : yNarrow;

///////////////////////////////////////////////////////////////////////////////
// Compute dot product of clipped beam position offset vector
// and salient rows of inverse sensitivity matrix.

// Computation state machine
localparam ST_IDLE       = 2'd0,
           ST_FILL       = 2'd1,
           ST_ACCUMULATE = 2'd2;
reg [1:0] state = ST_IDLE;

reg fofbReadoutActive_d, fofbReadoutValid_d = 0;
(*mark_debug=MATMUL_DEBUG*)reg accumulate = 0, clear = 0;
(*mark_debug=MATMUL_DEBUG*) reg sumValid = 0;
localparam FAKE_DATA_COUNTER_WIDTH = 12;
reg [FAKE_DATA_COUNTER_WIDTH-1:0] fakeDataCounter = 0;

always @(posedge clk) begin
    fofbReadoutActive_d <= fofbReadoutActive;
    fofbReadoutValid_d <= fofbReadoutValid;
    case (state)
    // Wait for new data to arrive or acquisition interval to end
    ST_IDLE: begin
        sumValid <= 0;
        if ((fofbReadoutValid && !fofbReadoutValid_d)
         ||  (!fofbReadoutActive && fofbReadoutActive_d)) begin
            fofbDSPreadoutAddress <= fofbDSPreadoutAddress + 1;
            clear <= 1;
            state <= ST_FILL;
        end
        else begin
            fofbDSPreadoutAddress <= 0;
        end
    end

    // Fill multiplier pipeline
    ST_FILL: begin
        xFake <= 0;
        yFake <= 0;
        clear <= 0;
        fofbDSPreadoutAddress <= fofbDSPreadoutAddress + 1;
        if (fofbDSPreadoutAddress[2:0] == MULTIPLIER_LATENCY) begin
            accumulate <= 1;
            state <= ST_ACCUMULATE;
        end
    end

    // Accumulate
    ST_ACCUMULATE: begin
        fofbDSPreadoutAddress <= fofbDSPreadoutAddress + 1;
        if (fofbDSPreadoutAddress == MULTIPLIER_LATENCY) begin
            if (fakeDataCounter[FAKE_DATA_COUNTER_WIDTH-1]) begin
                fakeDataCounter <= 0;
                xFake <=  1000000;
                yFake <= -1000000;
            end
            else begin
                fakeDataCounter <= fakeDataCounter + 1;
            end
            accumulate <= 0;
            sumValid <= 1;
            state <= ST_IDLE;
        end
    end
    default: ;
    endcase
end

// Matrix mulitplication result

//////////////////////////////////////////////////////////////////////////////
// Replicated multiply-accumulate operations -- one per output value
genvar r;
generate
for (r = 0 ; r < RESULT_COUNT ; r = r + 1) begin : fofbRow
localparam MAT_DBG = (r == 0) ? MATMUL_DEBUG : "false";
(*mark_debug=MAT_DBG*)wire[COEFFICIENT_WIDTH-1:0]coefficientY,coefficientX;
wire weaX, weaY;
assign weaX = coefficientWriteStrobe && (coefficientWritePlane == 0)
                                     && (coefficientWriteRow == r);
assign weaY = coefficientWriteStrobe && (coefficientWritePlane == 1)
                                     && (coefficientWriteRow == r);

// Coefficient DPRAM -- half a row of inverse sensitivity matrix each
fofbDataDPRAM #(.DATA_WIDTH(COEFFICIENT_WIDTH)) coefficientDPRAMX (
                                            .clk(clk),
                                            .wea(weaX),
                                            .addra(coefficientWriteColumn),
                                            .dina(coefficientWriteValue),
                                            .addrb(fofbDSPreadoutAddress),
                                            .doutb(coefficientX));
fofbDataDPRAM #(.DATA_WIDTH(COEFFICIENT_WIDTH)) coefficientDPRAMY (
                                            .clk(clk),
                                            .wea(weaY),
                                            .addra(coefficientWriteColumn),
                                            .dina(coefficientWriteValue),
                                            .addrb(fofbDSPreadoutAddress),
                                            .doutb(coefficientY));

// Multiply position error by coefficient
wire [PRODUCT_WIDTH-1:0] productY, productX;
(*mark_debug=MAT_DBG*)reg[ACCUMULATOR_WIDTH-1:0]accumulatorY, accumulatorX;
`ifndef SIMULATE
fofbCoefficientMul mulX (.CLK(clk),
                         .A(xVal),
                         .B(coefficientX),
                         .P(productX));
fofbCoefficientMul mulY (.CLK(clk),
                         .A(yVal),
                         .B(coefficientY),
                         .P(productY));
`endif

// Accumulate dot product
localparam SUM_WIDTH = ACCUMULATOR_WIDTH + 1;
wire [SUM_WIDTH-1:0] sum;
assign sum = {accumulatorX[ACCUMULATOR_WIDTH-1], accumulatorX} +
             {accumulatorY[ACCUMULATOR_WIDTH-1], accumulatorY};
always @(posedge clk)begin
    if (clear) begin
        accumulatorX <= 0;
        accumulatorY <= 0;
    end
    else if (accumulate) begin
        accumulatorX <= accumulatorX +
                        {{PRODUCT_WIDEN{productX[PRODUCT_WIDTH-1]}}, productX};
        accumulatorY <= accumulatorY +
                        {{PRODUCT_WIDEN{productY[PRODUCT_WIDTH-1]}}, productY};
    end
end

// Clip matrix multiplication result
(*mark_debug=MAT_DBG*) wire [RESULT_WIDTH-1:0] clippedSum;
reduceWidth #(.IWIDTH(SUM_WIDTH-MATMUL_LSB_OFFSET),
              .OWIDTH(RESULT_WIDTH))
                reduceSum (.I(sum[SUM_WIDTH-1:MATMUL_LSB_OFFSET]),
                           .O(clippedSum));

// Deliver result
assign dout[RESULT_WIDTH*r+:RESULT_WIDTH] = clippedSum;
always @(posedge clk) begin
    if ((r == 0) && sumValid) begin
        doutToggle <= !doutToggle;
    end
end

end /* endfor */
endgenerate

// End of replicated code

endmodule
