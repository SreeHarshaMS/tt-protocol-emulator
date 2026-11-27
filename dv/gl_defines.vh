// Prepended to the file list by run_all.ps1 -Gates: selects the gate-level variants of the testbenches
// and gives the netlist and cell models (which have no `timescale) the same time unit.
`timescale 1ns/1ps
`define GL
