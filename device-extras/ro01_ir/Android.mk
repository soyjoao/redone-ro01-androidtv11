LOCAL_PATH := $(call my-dir)

include $(CLEAR_VARS)
LOCAL_MODULE := ro01_ir_daemon
LOCAL_SRC_FILES := ro01_ir_daemon.c
LOCAL_CFLAGS := -Wall -Wextra -O2
LOCAL_MODULE_TAGS := optional
include $(BUILD_EXECUTABLE)
