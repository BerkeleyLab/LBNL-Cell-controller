# FOFB Ethernet PCS/PMA reset synchronizer (psTx),
# from the example design

set_false_path -to [get_pins -of [get_cells -hierarchical -filter {NAME =~ *psTx*/core_resets_i/pma_reset_pipe_reg*}] -filter {REF_PIN_NAME =~ PRE}]
set_false_path -to [get_pins -of [get_cells -hierarchical -filter {NAME =~ *psTx*/core_resets_i/pma_reset_pipe_reg[0]}] -filter {REF_PIN_NAME =~ D}]
