module fofbPCS_PMA_shared_resets
   (
    input        reset,                    // Asynchronous reset for entire core.
    input        independent_clock_bufg,   // System clock
    output       pma_reset                 // Synchronous transcevier PMA reset
);

(* ASYNC_REG = "TRUE" *)
reg   [3:0]  pma_reset_pipe;

//---------------------------------------------------------------------------
// Transceiver PMA reset circuitry
//---------------------------------------------------------------------------

always @(posedge independent_clock_bufg or posedge reset) begin
   if (reset == 1'b1) begin
      pma_reset_pipe <= 4'b1111;
   end
   else begin
      pma_reset_pipe <= {pma_reset_pipe[2:0], reset};
   end
end

assign pma_reset = pma_reset_pipe[3] ;

endmodule
