#!/bin/bash
# Pure message helpers for scripts/RESTORE_ALL.sh.
#
# Sourced by RESTORE_ALL.sh after common_functions.sh defines the colour
# variables (CYAN/GREEN/YELLOW/NC). These functions take all input as
# arguments, write only to stdout and never touch the main-flow state.

# shellcheck disable=SC2154 # colours are defined by common_functions.sh before sourcing

print_header() {
    echo ""
    echo -e "${CYAN}======================================${NC}"
    echo -e "${CYAN}  $1${NC}"
    echo -e "${CYAN}======================================${NC}"
    echo ""
}

show_menu() {
    echo -e "${YELLOW}🎯 What to restore?${NC}"
    echo ""
    echo -e "  ${GREEN}1${NC}) Project files only"
    echo -e "  ${GREEN}2${NC}) Database only"
    echo -e "  ${GREEN}3${NC}) Project + database"
    echo -e "  ${GREEN}4${NC}) Exit"
    echo ""
}
