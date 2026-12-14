// Synchronize an async reset to a clock domain.
// Implements an async assertion and sync deassertion

`resetall
`default_nettype none

module rst_sync #(
    parameter int unsigned NUM_STAGES = 2
) (
    input  wire logic dst_clk,

    // Async reset
    input  wire logic rst_a,
    output wire logic rst_out
);

(* ASYNC_REG = "TRUE" *) logic [NUM_STAGES-1:0] sync = '1;

always_ff @(posedge dst_clk or posedge rst_a) begin
    if (rst_a) begin
        sync <= '1;
    end
    else begin
        sync <= {sync[NUM_STAGES-2:0], 1'b0};
    end
end

assign rst_out = sync[NUM_STAGES-1];

endmodule

`resetall
