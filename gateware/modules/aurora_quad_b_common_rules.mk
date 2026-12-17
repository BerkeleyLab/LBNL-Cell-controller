aurora_quad_b_common_DIR = $(MODULES_DIR)/aurora_quad_b_common
__aurora_quad_b_common_SRCS = \
    aurora_quad_b_common.v
aurora_quad_b_common_SRCS = $(addprefix $(aurora_quad_b_common_DIR)/, $(__aurora_quad_b_common_SRCS))
aurora_quad_b_common_VERSION = 1.0
aurora_quad_b_common_TARGET = _gen/aurora_quad_b_common

IP_CORES_CUSTOM += aurora_quad_b_common
IP_CORES_CUSTOM_TARGET_DIRS += $(aurora_quad_b_common_TARGET)

aurora_quad_b_common: $(aurora_quad_b_common_SRCS)
	$(VIVADO_CREATE_IP) $@ $($@_TARGET) $($@_VERSION) $^
	touch $@

CLEAN += aurora_quad_b_common
CLEAN_DIRS += $(aurora_quad_b_common_TARGET)
