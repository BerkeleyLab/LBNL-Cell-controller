// Sends triggers safely to the destination domain
//
// This module preserves the trigger shape

`resetall
`default_nettype none

module trigger_cdc #(
    // Number of trigger bits
    parameter int unsigned NUM_TRIG = 8,
    // FIFO depth = 2**AW
    parameter int unsigned FIFO_AW = 4
) (
    input wire logic                    rst_a,

    input wire logic                    src_clk,
    input wire logic [NUM_TRIG-1:0]     src_trig,

    output wire logic                   src_overflow,

    input wire logic                    dst_clk,
    output wire logic [NUM_TRIG-1:0]    dst_trig
);

///////////////////////////////////////////////////////
// Trigger detection
///////////////////////////////////////////////////////

// Source and destination reset sync
logic src_rst;

rst_sync
  src_rst_sync (
    .dst_clk(src_clk),

    .rst_a(rst_a),
    .rst_out(src_rst)
);

// On any change, send it to the destination domain
logic [NUM_TRIG-1:0] trig_d = '0;
logic overflow = '0;
logic changed;
logic full;

assign changed = |(src_trig ^ trig_d);

always_ff @(posedge src_clk) begin
    if (src_rst) begin
        trig_d <= '0;
        overflow <= '0;
    end
    else begin
        trig_d <= src_trig;

        if (changed && full) begin
            overflow <= 1'b1;
        end
    end
end

assign src_overflow = overflow;

///////////////////////////////////////////////////////
// FIFO CDC
///////////////////////////////////////////////////////

logic empty;
logic we, re;
logic [NUM_TRIG-1:0] dout;

assign we = changed && !full && !src_rst;

fifo_2c #(
    .dw(NUM_TRIG),
    .aw(FIFO_AW)
) fifo_cdc (
    .wr_clk(src_clk),
    .we(we),
    .din(src_trig),
    .full(full),

    .rd_clk(dst_clk),
    .re(re),
    .dout(dout),
    .empty(empty)
);

///////////////////////////////////////////////////////
// Trigger output
///////////////////////////////////////////////////////

logic dst_rst;

rst_sync
  dst_rst_sync (
    .dst_clk(dst_clk),

    .rst_a(rst_a),
    .rst_out(dst_rst)
);

logic re_d = '0;
logic [NUM_TRIG-1:0] trig_out = '0;
assign re = !empty && !dst_rst;

always_ff @(posedge dst_clk) begin
    if (dst_rst) begin
        re_d <= '0;
        trig_out <= '0;
    end
    else begin
        re_d <= re;
        if (re_d) begin
            trig_out <= dout;
        end
    end
end

assign dst_trig = trig_out;

endmodule

`resetall
