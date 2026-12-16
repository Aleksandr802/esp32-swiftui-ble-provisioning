cmake_minimum_required(VERSION 3.16)

# Firmware version. Set here so the build does not ask git for it.
set(PROJECT_VER "1.0.0")

include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(ble_provisioning_lite)
