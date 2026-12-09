`timescale 1 ns /  1ns

module psSetpointCalc_tb;

parameter SOFT_START_STEPS   = 4;
parameter RESULT_COUNT       = 24;
parameter DIN_WIDTH          = 26;
parameter DBUS_WIDTH         = 32;
parameter KP_WIDTH           = 22;
parameter KP_INTEGER_WIDTH   = 4;  /* kp range [0,16) */
parameter KI_WIDTH           = 22;
parameter KI_INTEGER_WIDTH   = 4;  /* ki range [0,16) */
parameter PS_OFFSET_WIDTH    = 28;
parameter RESULT_WIDTH       = 32;

parameter CLIP_WIDTH = PS_OFFSET_WIDTH;
parameter RESULT_COUNT_WIDTH = RESULT_COUNT == 1 ? 1 : $clog2(RESULT_COUNT);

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

wire [KP_WIDTH-1:0] unityKP = 1 << (KP_WIDTH - KP_INTEGER_WIDTH);
wire [KI_WIDTH-1:0] unityKI = 1 << (KI_WIDTH - KI_INTEGER_WIDTH);

// Produce test data
reg signed [DIN_WIDTH-1:0] dinBase = 0;
genvar c;
generate
    for(c = 0 ; c < RESULT_COUNT ; c = c + 1) begin
        assign din[c*DIN_WIDTH+:DIN_WIDTH] = dinBase + c;
    end
endgenerate

// Check results
reg [KP_WIDTH-1:0] kps [0:RESULT_COUNT-1];
reg [KP_WIDTH-1:0] kis [0:RESULT_COUNT-1];
reg [CLIP_WIDTH-1:0] kpClipLevels [0:RESULT_COUNT-1];
reg [CLIP_WIDTH-1:0] kiClipLevels [0:RESULT_COUNT-1];
reg [CLIP_WIDTH-1:0] accClipLevels [0:RESULT_COUNT-1];
reg [1:0] accCfg;
reg signed [PS_OFFSET_WIDTH-1:0] psOffsets [0:RESULT_COUNT-1];
reg [CLIP_WIDTH-1:0] psClipLevels [0:RESULT_COUNT-1];
reg signed [31:0] expected;
integer fail = 0, idx = 0, softNum = 0;
integer ikp, iki;
integer kpLimit, kpTerm = 0;
integer kiLimit, kiTerm = 0;
integer psLimit, accLimit, accTerm = 0;
integer acc [0:RESULT_COUNT-1];

integer i;
initial begin
    for (i = 0; i < RESULT_COUNT; i = i + 1) begin
        acc[i] = 0;
    end
end

wire accClr = accCfg[0];
wire accFreeze = accCfg[1];

always @(posedge clk) begin
    if (accClr) begin
        for (i = 0; i < RESULT_COUNT; i = i + 1) begin
            acc[i] = 0;
        end
    end

    if (SETPOINT_TVALID) begin
        ikp = $rtoi($itor(kps[idx]) / unityKP);

        // Prop term component
        kpTerm = ((dinBase + idx) * ikp * softNum) / SOFT_START_STEPS;
        kpLimit = kpClipLevels[idx];
        if (kpTerm > kpLimit) kpTerm = kpLimit;
        if (kpTerm < -kpLimit) kpTerm = -kpLimit;

        iki = $rtoi($itor(kis[idx]) / unityKI);

        // Intg term component
        kiTerm = ((dinBase + idx) * iki * softNum) / SOFT_START_STEPS;
        kiLimit = kiClipLevels[idx];
        if (kiTerm > kiLimit) kiTerm = kiLimit;
        if (kiTerm < -kiLimit) kiTerm = -kiLimit;

        accLimit = accClipLevels[idx];

        if (!accFreeze) begin
            acc[idx] = acc[idx] + kiTerm;
        end

        if (acc[idx] > accLimit) acc[idx] = accLimit;
        if (acc[idx] < -accLimit) acc[idx] = -accLimit;
        accTerm = acc[idx];

        expected = psOffsets[idx] - (accTerm + kpTerm);
        psLimit = psClipLevels[idx];
        if (expected > psLimit) expected = psLimit;
        if (expected < -psLimit) expected = -psLimit;
        if (expected == SETPOINT_TDATA) begin
            $display("Channel %2d, %d (%X) -- PASS", idx,
                                       $signed(SETPOINT_TDATA), SETPOINT_TDATA);
        end
        else begin
            fail = 1;
            $display("Channel %d, Expect %d (%X), got %d (%X) -- FAIL", idx,
                                       expected, expected,
                                       $signed(SETPOINT_TDATA), SETPOINT_TDATA);
        end
        idx = idx + 1;
        if (SETPOINT_TLAST) idx = 0;
    end
end

//
// Create clock
//
always begin
    #5 clk = ~clk;
end

integer chan;

initial
begin
    $dumpfile("psSetpointCalc.vcd");
    $dumpvars(0, psSetpointCalc_tb);

    for (i = 0; i < RESULT_COUNT; i = i + 1) begin
        $dumpvars(0, psSetpointCalc.acc[i]);
    end

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        case (chan)
        0:  begin
            setKP(chan, unityKP);
            setKI(chan, unityKI);
        end

        RESULT_COUNT - 2: begin
            setKP(chan, 2*unityKP);
            setKI(chan, 2*unityKI);
        end

        RESULT_COUNT - 1: begin
            setKP(chan, 4*unityKP);
            setKI(chan, 4*unityKI);
        end

        default: begin
            setKP(chan, 0);
            setKI(chan, 0);
        end

        endcase
    end

    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        setKpClipLevel(chan, {1'b0, {CLIP_WIDTH-1{1'b1}}});
        setKiClipLevel(chan, {1'b0, {CLIP_WIDTH-1{1'b1}}});
        setAccClipLevel(chan, {1'b0, {CLIP_WIDTH-1{1'b1}}});
        setAccCfg(1'b0, 1'b0);
        setPsOffst(chan, 1024+chan);
        setSupplyClipLevel(chan, {1'b0, {CLIP_WIDTH-1{1'b1}}});
    end

    #100 ;
    @(posedge clk); fofbEnabled <= 1; @(posedge clk);
    for (i = 0 ; i < 6 ; i = i + 1) newData(64);
    for (i = 0 ; i < 2 ; i = i + 1) newData(128);
    for (i = 0 ; i < 2 ; i = i + 1) newData(-128);
    @(posedge clk); fofbEnabled <= 0; @(posedge clk);
    for (i = 0 ; i < 6 ; i = i + 1) newData(64);
    @(posedge clk); fofbEnabled <= 1; @(posedge clk);
    for (i = 0 ; i < 6 ; i = i + 1) newData(64);
    setSupplyClipLevel(0, 100);
    setSupplyClipLevel(4, 100);
    newData(1280);
    newData(-1280);
    setSupplyClipLevel(22, 100000);
    newData(-1280000);
    newData( 1280000);
    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        setPsOffst(chan, 10240000+chan);
    end
    newData(-12800000);
    newData( 12800000);
    for (chan = 0 ; chan < RESULT_COUNT ; chan = chan + 1) begin
        setKpClipLevel(chan, (chan + 1) * 100);
        setKiClipLevel(chan, (chan + 1) * 80);
        setAccClipLevel(chan, (chan + 1) * 200);
        setSupplyClipLevel(chan, {1'b0, {CLIP_WIDTH-1{1'b1}}});
    end
    newData(64);
    newData(-64);
    newData(1280);
    newData(-1280);

    setAccCfg(1'b1, 1'b0);
    newData(128000);

    if (fail) begin
        $display("# FAIL");
        $stop(0);
    end else begin
        $display("# PASS");
        $finish(0);
    end
end

task setKP;
    input [RESULT_COUNT_WIDTH-1:0] channel;
    input         [KP_WIDTH-1:0] kp;
    begin
        @(posedge clk) begin
            kpWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-KP_WIDTH{1'b0}}, kp };
            writeAddress <= channel;
        end
        kps[channel] = kp;
        @(posedge clk) begin
            kpWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
    end
endtask

task setKI;
    input [RESULT_COUNT_WIDTH-1:0] channel;
    input         [KI_WIDTH-1:0] ki;
    begin
        @(posedge clk) begin
            kiWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-KI_WIDTH{1'b0}}, ki };
            writeAddress <= channel;
        end
        kis[channel] = ki;
        @(posedge clk) begin
            kiWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
    end
endtask

task setPsOffst;
    input [RESULT_COUNT_WIDTH-1:0] channel;
    input         [PS_OFFSET_WIDTH-1:0] psOffset;
    begin
        @(posedge clk) begin
            psOffsetWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-PS_OFFSET_WIDTH{1'b0}}, psOffset };
            writeAddress <= channel;
        end
        psOffsets[channel] = psOffset;
        @(posedge clk) begin
            psOffsetWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
    end
endtask

task setSupplyClipLevel;
    input [RESULT_COUNT_WIDTH-1:0] channel;
    input         [CLIP_WIDTH-1:0] psClipLevel;
    begin
        @(posedge clk) begin
            psClipWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-PS_OFFSET_WIDTH{1'b0}}, psClipLevel };
            writeAddress <= channel;
        end
        psClipLevels[channel] = psClipLevel;
        @(posedge clk) begin
            psClipWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
    end
endtask

task setKpClipLevel;
    input [RESULT_COUNT_WIDTH-1:0] channel;
    input         [CLIP_WIDTH-1:0] kpClipLevel;
    begin
        @(posedge clk) begin
            kpClipWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-PS_OFFSET_WIDTH{1'b0}}, kpClipLevel };
            writeAddress <= channel;
        end
        kpClipLevels[channel] = kpClipLevel;
        @(posedge clk) begin
            kpClipWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
    end
endtask

task setKiClipLevel;
    input [RESULT_COUNT_WIDTH-1:0] channel;
    input         [CLIP_WIDTH-1:0] kiClipLevel;
    begin
        @(posedge clk) begin
            kiClipWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-PS_OFFSET_WIDTH{1'b0}}, kiClipLevel };
            writeAddress <= channel;
        end
        kiClipLevels[channel] = kiClipLevel;
        @(posedge clk) begin
            kiClipWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
    end
endtask

task setAccClipLevel;
    input [RESULT_COUNT_WIDTH-1:0] channel;
    input         [CLIP_WIDTH-1:0] accClipLevel;
    begin
        @(posedge clk) begin
            accClipWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-PS_OFFSET_WIDTH{1'b0}}, accClipLevel };
            writeAddress <= channel;
        end
        accClipLevels[channel] = accClipLevel;
        @(posedge clk) begin
            accClipWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
    end
endtask

task setAccCfg;
    input clr;
    input freeze;
    begin
        @(posedge clk) begin
            accCfgWriteStrobe <= 1;
            GPIO_OUT <= { {DBUS_WIDTH-2{1'b0}}, freeze, clr};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
        accCfg = {freeze, clr};
        @(posedge clk) begin
            accCfgWriteStrobe <= 0;
            GPIO_OUT <= {DBUS_WIDTH{1'bx}};
            writeAddress <= {RESULT_COUNT_WIDTH{1'bx}};
        end
        // clr is a self-clearing bit
        accCfg = {freeze, 1'b0};
    end
endtask

task newData;
    input [DIN_WIDTH-1:0] value;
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
