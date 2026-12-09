`timescale 1 ns /  1ns

// The model is:
//   softF   = softNum * 2^15 / SOFT_START_STEPS        (unity = 2^15)
//   adjK    = floor(k * softF / 2^15)
//   term    = clip(floor(-din * adjK / 2^(K_WIDTH-K_INTEGER_WIDTH)), kClip)
//   acc     = clip(acc + kiTerm, accClip)     (acc + 0 when frozen)
//   fwd     = sat28(acc + kpTerm)
//   setp    = clip(psOffset + fwd, psClip)

module psSetpointCalc_tb #(
    parameter SOFT_START_STEPS   = 4,
    parameter RESULT_COUNT       = 24,
    parameter DIN_WIDTH          = 26,
    parameter DBUS_WIDTH         = 32,
    parameter K_WIDTH            = 22,
    parameter K_INTEGER_WIDTH    = 4,  /* k range [0,16) */
    parameter PS_OFFSET_WIDTH    = 28,
    parameter RESULT_WIDTH       = 32,
    parameter SETPOINT_WIDTH     = 28,

    parameter CLIP_WIDTH = PS_OFFSET_WIDTH,
    parameter RESULT_COUNT_WIDTH = RESULT_COUNT == 1 ? 1 : $clog2(RESULT_COUNT)
) ();

// Arbitrary value
localparam integer UNITY_SOFT_WIDTH = 16;
localparam integer UNITY_SOFT = 1 << (UNITY_SOFT_WIDTH-1);
localparam integer MAX_CLIP = (1 << (CLIP_WIDTH-1)) - 1;
localparam integer SAT_MAX = (1 << (SETPOINT_WIDTH-1)) - 1;
localparam integer SAT_MIN = -(1 << (SETPOINT_WIDTH-1));

// register indeces
localparam CSR_REG_KP_IDX = 0;
localparam CSR_REG_KI_IDX = 1;
localparam CSR_REG_KP_CLIP_IDX = 2;
localparam CSR_REG_KI_CLIP_IDX = 3;
localparam CSR_REG_ACC_CLIP_IDX = 4;
localparam CSR_REG_ACC_CFG_IDX = 5;
localparam CSR_REG_PS_OFFSET_IDX = 6;
localparam CSR_REG_PS_CLIP_IDX = 7;

reg clk = 1;
reg kpWriteStrobe = 0;
reg kiWriteStrobe = 0;
reg kpClipWriteStrobe = 0;
reg kiClipWriteStrobe = 0;
reg accClipWriteStrobe = 0;
reg accCfgWriteStrobe = 0;
reg psOffsetWriteStrobe = 0;
reg psClipWriteStrobe = 0;
reg [RESULT_COUNT_WIDTH-1:0] writeAddress;
reg [DBUS_WIDTH-1:0] GPIO_OUT;
wire [RESULT_COUNT*DIN_WIDTH-1:0] din;
reg dinToggle = 0;
reg fofbEnabled = 0;
wire SETPOINT_TVALID, SETPOINT_TLAST;
wire [RESULT_WIDTH-1:0] SETPOINT_TDATA;

// Device under test
psSetpointCalc #(
    .SOFT_START_STEPS(SOFT_START_STEPS),
    .RESULT_COUNT(RESULT_COUNT),
    .DIN_WIDTH(DIN_WIDTH),
    .DBUS_WIDTH(DBUS_WIDTH))
  psSetpointCalc (
    .clk(clk),
    .fofbEnabled(fofbEnabled),
    .kpWriteStrobe(kpWriteStrobe),
    .kiWriteStrobe(kiWriteStrobe),
    .kpClipWriteStrobe(kpClipWriteStrobe),
    .kiClipWriteStrobe(kiClipWriteStrobe),
    .accClipWriteStrobe(accClipWriteStrobe),
    .accCfgWriteStrobe(accCfgWriteStrobe),
    .psOffsetWriteStrobe(psOffsetWriteStrobe),
    .psClipWriteStrobe(psClipWriteStrobe),
    .writeAddress(writeAddress),
    .writeData(GPIO_OUT),
    .dinToggle(dinToggle),
    .din(din),
    .SETPOINT_TVALID(SETPOINT_TVALID),
    .SETPOINT_TLAST(SETPOINT_TLAST),
    .SETPOINT_TDATA(SETPOINT_TDATA));

wire [K_WIDTH-1:0] unityK = 1 << (K_WIDTH - K_INTEGER_WIDTH);

// Produce test data
reg signed [DIN_WIDTH-1:0] dinBase = 0;
genvar c;
generate
    for (c = 0 ; c < RESULT_COUNT ; c = c + 1) begin
        assign din[c*DIN_WIDTH+:DIN_WIDTH] = dinBase + c;
    end
endgenerate

// Check results
integer kps [0:RESULT_COUNT-1];
integer kis [0:RESULT_COUNT-1];
integer kpClips [0:RESULT_COUNT-1];
integer kiClips [0:RESULT_COUNT-1];
integer accClips [0:RESULT_COUNT-1];
integer psClips [0:RESULT_COUNT-1];
integer psOffsets [0:RESULT_COUNT-1];
reg [1:0] accCfg;
integer fail = 0, idx = 0, softNum = 0;
reg signed [63:0] acc [0:RESULT_COUNT-1];

integer i;
initial begin
    for (i = 0; i < RESULT_COUNT; i = i + 1) begin
        acc[i] = 0;
    end
end

////////////////////////////////////////////////////////////////////////
// Model functions. All math in 64-bits to detect potential
// overflows and math errors
////////////////////////////////////////////////////////////////////////
function automatic signed [63:0] clip (
    input signed [63:0] v,
    input signed [63:0] lim
);
begin
    if (v > lim) begin
        clip = lim;
    end
    else if (v < -lim) begin
        clip = -lim;
    end
    else begin
        clip = v;
    end
end
endfunction

function automatic signed [63:0] gainTerm (
    input signed [63:0] d,
    input signed [63:0] k,
    input signed [63:0] lim,
    input integer softNum);
reg signed [63:0] softF, adjK, prod;
begin
    softF = (softNum * UNITY_SOFT) / SOFT_START_STEPS;
    adjK = (k * softF) >>> (UNITY_SOFT_WIDTH-1);
    prod = -d * adjK;
    gainTerm = clip(prod >>> (K_WIDTH-K_INTEGER_WIDTH), lim);
end
endfunction

reg accFreeze = 0;
reg signed [63:0] dval, kpTerm, kiTerm, fwd, expected;

always @(posedge clk) begin
    if (SETPOINT_TVALID) begin
        dval = $signed(dinBase) + idx;

        // Prop term component
        kpTerm = gainTerm(dval, kps[idx], kpClips[idx], softNum);

        // Intg term component
        kiTerm = gainTerm(dval, kis[idx], kiClips[idx], softNum);

        if (accFreeze) begin
            acc[idx] = clip(acc[idx], accClips[idx]);
        end
        else begin
            acc[idx] = clip(acc[idx] + kiTerm, accClips[idx]);
        end

        fwd = acc[idx] + kpTerm;

        // Saturate
        if (fwd > SAT_MAX) begin
            fwd = SAT_MAX;
        end

        if (fwd < SAT_MIN) begin
            fwd = SAT_MIN;
        end

        expected = clip(psOffsets[idx] + fwd, psClips[idx]);

        if (expected != $signed(SETPOINT_TDATA)) begin
            fail = 1;
            $display({"(%0t) ch %0d: expect %0d (%X) got %0d (%X)",
                      " (kpTerm %0d kiTerm %0d acc %0d) -- FAIL"},
                $time, idx, expected, expected,
                $signed(SETPOINT_TDATA), $signed(SETPOINT_TDATA),
                kpTerm, kiTerm, acc[idx]);
        end

        idx = idx + 1;

        if (SETPOINT_TLAST) begin
            if (idx != RESULT_COUNT) begin
                fail = 1;
                $display("(%0t) TLAST after %0d words -- FAIL",
                    $time, idx);
            end
            idx = 0;
        end
    end
end

//
// Create clock
//
always begin
    #5 clk = ~clk;
end

integer chan, j;

initial
begin
    $dumpfile("psSetpointCalc.vcd");
    $dumpvars(0, psSetpointCalc_tb);

    for (i = 0; i < RESULT_COUNT; i = i + 1) begin
        $dumpvars(0, psSetpointCalc.acc[i]);
    end

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        case (chan)
        0:
            writeReg(CSR_REG_KP_IDX, chan, unityK);
        1:
            writeReg(CSR_REG_KP_IDX, chan, unityK / 2);
        2:
            writeReg(CSR_REG_KP_IDX, chan, unityK + unityK / 4);
        RESULT_COUNT - 2:
            writeReg(CSR_REG_KP_IDX, chan, 2 * unityK);
        RESULT_COUNT - 1:
            writeReg(CSR_REG_KP_IDX, chan, 4 * unityK);

        default:
            writeReg(CSR_REG_KP_IDX, chan, 0);
        endcase

        case (chan)
        0:
            writeReg(CSR_REG_KI_IDX, chan, unityK / 4);
        3:
            writeReg(CSR_REG_KI_IDX, chan, unityK);
        5:
            writeReg(CSR_REG_KI_IDX, chan, 3 * unityK + 3 * unityK / 4);
        RESULT_COUNT - 1:
            writeReg(CSR_REG_KI_IDX, chan, unityK / 2);
        default:
            writeReg(CSR_REG_KI_IDX, chan, 0);
        endcase

        writeReg(CSR_REG_KP_CLIP_IDX, chan, MAX_CLIP);
        writeReg(CSR_REG_KI_CLIP_IDX, chan, MAX_CLIP);
        writeReg(CSR_REG_ACC_CLIP_IDX, chan, MAX_CLIP);
        writeReg(CSR_REG_PS_OFFSET_IDX, chan, 1024 + chan);
        writeReg(CSR_REG_PS_CLIP_IDX, chan, MAX_CLIP);

    end

    #100 ;
    @(posedge clk); fofbEnabled <= 1; @(posedge clk);
    for (i = 0 ; i < 6 ; i = i + 1) newData(64);
    for (i = 0 ; i < 2 ; i = i + 1) newData(128);
    for (i = 0 ; i < 2 ; i = i + 1) newData(-128);
    checkAcc();

    @(posedge clk); fofbEnabled <= 0; @(posedge clk);
    for (i = 0 ; i < 6 ; i = i + 1) newData(64);

    @(posedge clk); fofbEnabled <= 1; @(posedge clk);
    for (i = 0 ; i < 6 ; i = i + 1) newData(64);

    writeReg(CSR_REG_PS_CLIP_IDX, 0, 100);
    writeReg(CSR_REG_PS_CLIP_IDX, 4, 100);

    newData(1280);
    newData(-1280);

    writeReg(CSR_REG_PS_CLIP_IDX, RESULT_COUNT - 2, 100000);

    newData(-1280000);
    newData( 1280000);

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        writeReg(CSR_REG_PS_OFFSET_IDX, chan, 10240000 + chan);
    end

    newData(-12800000);
    newData( 12800000);

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        writeReg(CSR_REG_PS_CLIP_IDX, chan, MAX_CLIP);
    end

    newData(-30000000);
    newData( 30000000);

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        writeReg(CSR_REG_KP_CLIP_IDX,  chan, (chan + 1) * 100);
        writeReg(CSR_REG_KI_CLIP_IDX,  chan, (chan + 1) * 50);
        writeReg(CSR_REG_ACC_CLIP_IDX, chan, (chan + 1) * 200);
    end

    newData(64);
    newData(-64);

    for (j = 0 ; j < 8 ; j = j + 1) begin
        newData(1280);
    end

    for (j = 0 ; j < 8 ; j = j + 1) begin
        newData(-1280);
    end

    checkAcc();

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1)
        writeReg(CSR_REG_ACC_CLIP_IDX, chan, 10);

    newData(0);
    checkAcc();

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        writeReg(CSR_REG_KP_CLIP_IDX,  chan, MAX_CLIP);
        writeReg(CSR_REG_KI_CLIP_IDX,  chan, MAX_CLIP);
        writeReg(CSR_REG_ACC_CLIP_IDX, chan, MAX_CLIP);
    end

    for (j = 0 ; j < 4 ; j = j + 1) begin
        newData(500);
    end

    writeReg(CSR_REG_ACC_CFG_IDX, 0, 2'b10);
    accFreeze = 1;

    for (j = 0 ; j < 4 ; j = j + 1) begin
        newData(777);
    end

    checkAcc();

    writeReg(CSR_REG_ACC_CFG_IDX, 0, 2'b00);
    accFreeze = 0;

    for (j = 0 ; j < 2 ; j = j + 1) begin
        newData(777);
    end

    checkAcc();

    writeReg(CSR_REG_ACC_CFG_IDX, 0, 2'b01);

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        acc[chan] = 0;
    end

    repeat (2) begin
        @(posedge clk);
    end

    checkAcc();

    for (j = 0 ; j < 3 ; j = j + 1) begin
        newData(300);
    end

    checkAcc();

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1)
        writeReg(CSR_REG_KI_IDX, chan, unityK / 2 + chan * (unityK / 8));

    for (j = 0 ; j < RESULT_COUNT + 12 ; j = j + 1) begin
        newData(300);
        newData(300);
    end

    checkAcc();

    for (j = 0 ; j < 3 ; j = j + 1) begin
        newData(300);
    end

    checkAcc();

    for (j = 0 ; j < 500 ; j = j + 1) begin
        @(posedge clk);
    end

    if (fail) begin
        $display("# FAIL");
        $stop(0);
    end else begin
        $display("# PASS");
        $finish(0);
    end
end

task writeReg (
    input integer sel,
    input integer channel,
    input integer value
);
begin
    @(posedge clk) begin
        case (sel)
        CSR_REG_KP_IDX:
            kpWriteStrobe <= 1;
        CSR_REG_KI_IDX:
            kiWriteStrobe <= 1;
        CSR_REG_KP_CLIP_IDX:
            kpClipWriteStrobe <= 1;
        CSR_REG_KI_CLIP_IDX:
            kiClipWriteStrobe <= 1;
        CSR_REG_ACC_CLIP_IDX:
            accClipWriteStrobe <= 1;
        CSR_REG_ACC_CFG_IDX:
            accCfgWriteStrobe <= 1;
        CSR_REG_PS_OFFSET_IDX:
            psOffsetWriteStrobe <= 1;
        CSR_REG_PS_CLIP_IDX:
            psClipWriteStrobe <= 1;
        endcase

        GPIO_OUT <= value;
        writeAddress <= channel;
    end

    case (sel)
    CSR_REG_KP_IDX:
        kps[channel] = value;
    CSR_REG_KI_IDX:
        kis[channel] = value;
    CSR_REG_KP_CLIP_IDX:
        kpClips[channel] = value;
    CSR_REG_KI_CLIP_IDX:
        kiClips[channel] = value;
    CSR_REG_ACC_CLIP_IDX:
        accClips[channel] = value;
    CSR_REG_PS_OFFSET_IDX:
        psOffsets[channel] = value;
    CSR_REG_PS_CLIP_IDX:
        psClips[channel] = value;
    endcase

    @(posedge clk) begin
        kpWriteStrobe <= 0;
        kiWriteStrobe <= 0;
        kpClipWriteStrobe <= 0;
        kiClipWriteStrobe <= 0;
        accClipWriteStrobe <= 0;
        accCfgWriteStrobe <= 0;
        psOffsetWriteStrobe <= 0;
        psClipWriteStrobe <= 0;
        GPIO_OUT <= {DBUS_WIDTH{1'bx}};
        writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
    end
end
endtask

task checkAcc();
integer ch;
begin
    for (ch = 0 ; ch < RESULT_COUNT ; ch = ch + 1) begin
        if ($signed(psSetpointCalc.acc[ch]) != acc[ch]) begin
            fail = 1;
            $display("(%0t): acc[%0d] expect %0d (%X) got %0d (%X) -- FAIL",
                     $time, ch, acc[ch], acc[ch],
                     $signed(psSetpointCalc.acc[ch]), $signed(psSetpointCalc.acc[ch]));
        end
    end
end
endtask

task newData (
    input [DIN_WIDTH-1:0] value
);
begin
    if (fofbEnabled) begin
        if (softNum < SOFT_START_STEPS) softNum = softNum + 1;
    end
    else begin
        if (softNum) softNum = softNum - 1;
    end
    @(posedge clk) begin
        dinBase <= value;
        dinToggle <= !dinToggle;
    end
    while (!(SETPOINT_TVALID && SETPOINT_TLAST)) # 10 ;
    #100 ;
end
endtask

endmodule
