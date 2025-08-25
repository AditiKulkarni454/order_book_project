# ModelSim DO script for High-Throughput Hardware Order Book
# This script compiles, elaborates, and runs the simulation with waveforms

# Clear any existing simulation
quit -sim

# Create and map work library
if {[file exists work]} {
    vdel -lib work -all
}
vlib work
vmap work work

# Set SystemVerilog compilation options
set SV_OPTS "+define+SIMULATION -sv -work work"

# Compile all RTL files in dependency order
echo "Compiling RTL files..."
vlog $SV_OPTS rtl/order_book_pkg.sv
vlog $SV_OPTS rtl/memory_manager.sv
vlog $SV_OPTS rtl/order_id_lut.sv
vlog $SV_OPTS rtl/message_decoder.sv
vlog $SV_OPTS rtl/bbo_tracker.sv
vlog $SV_OPTS rtl/order_engine.sv
vlog $SV_OPTS rtl/order_book.sv

# Compile testbench
echo "Compiling testbench..."
vlog $SV_OPTS tb/order_book_tb.sv

echo "Compilation successful!"

# Start simulation
echo "Starting simulation..."
vsim -voptargs=+acc work.order_book_tb

# Configure wave window
echo "Setting up waveforms..."

# Add clock and reset
add wave -divider "Clock & Reset"
add wave -color Yellow /order_book_tb/clk
add wave -color Red /order_book_tb/rst_n

# Add input interface
add wave -divider "Input Interface"
add wave -color Cyan /order_book_tb/s_axis_valid
add wave -color Cyan /order_book_tb/s_axis_ready
add wave -radix unsigned /order_book_tb/s_axis_msg.op_code
add wave -radix hex /order_book_tb/s_axis_msg.order_id
add wave -radix unsigned /order_book_tb/s_axis_msg.price
add wave -radix unsigned /order_book_tb/s_axis_msg.quantity
add wave -radix unsigned /order_book_tb/s_axis_msg.side

# Add BBO outputs
add wave -divider "Best Bid & Offer"
add wave -color Green /order_book_tb/best_bid.valid
add wave -radix unsigned /order_book_tb/best_bid.price
add wave -radix unsigned /order_book_tb/best_bid.quantity
add wave -color Magenta /order_book_tb/best_ask.valid
add wave -radix unsigned /order_book_tb/best_ask.price
add wave -radix unsigned /order_book_tb/best_ask.quantity
add wave -radix unsigned /order_book_tb/spread

# Add market status
add wave -divider "Market Status"
add wave -color Orange /order_book_tb/market_crossed
add wave /order_book_tb/spread_valid
add wave /order_book_tb/order_book_ready

# Add statistics
add wave -divider "Statistics"
add wave -radix unsigned /order_book_tb/total_messages_processed
add wave -radix unsigned /order_book_tb/invalid_messages
add wave -radix unsigned /order_book_tb/bid_orders_active
add wave -radix unsigned /order_book_tb/ask_orders_active
add wave -radix unsigned /order_book_tb/memory_utilization

# Add error signals
add wave -divider "Error Signals"
add wave -color Red /order_book_tb/memory_full_error
add wave -color Red /order_book_tb/lut_full_error
add wave -color Red /order_book_tb/system_error

# Add internal DUT signals for debugging
add wave -divider "Internal - Message Decoder"
add wave /order_book_tb/u_dut/u_message_decoder/state
add wave /order_book_tb/u_dut/u_message_decoder/decoder_busy

add wave -divider "Internal - Bid Engine"
add wave /order_book_tb/u_dut/u_bid_engine/state
add wave -radix hex /order_book_tb/u_dut/u_bid_engine/head_ptr
add wave /order_book_tb/u_dut/u_bid_engine/head_ptr_valid

add wave -divider "Internal - Ask Engine"  
add wave /order_book_tb/u_dut/u_ask_engine/state
add wave -radix hex /order_book_tb/u_dut/u_ask_engine/head_ptr
add wave /order_book_tb/u_dut/u_ask_engine/head_ptr_valid

add wave -divider "Internal - Memory Manager"
add wave /order_book_tb/u_dut/u_memory_manager/memory_full
add wave -radix unsigned /order_book_tb/u_dut/u_memory_manager/free_count

add wave -divider "Internal - BBO Tracker"
add wave /order_book_tb/u_dut/u_bbo_tracker/state
add wave -radix unsigned /order_book_tb/u_dut/u_bbo_tracker/update_counter

# Configure wave window display
configure wave -namecolwidth 250
configure wave -valuecolwidth 100
configure wave -justifyvalue left
configure wave -signalnamewidth 1
configure wave -snapdistance 10
configure wave -datasetprefix 0
configure wave -rowmargin 4
configure wave -childrowmargin 2
configure wave -gridoffset 0
configure wave -gridperiod 1
configure wave -griddelta 40
configure wave -timeline 0
configure wave -timelineunits ns

# Set up transcript logging
echo "Simulation setup complete. Starting test..."

# Run the simulation
run -all

# Zoom to fit all signals
wave zoom full

# Print final statistics
echo "=== Simulation Complete ==="
echo "Check the waveforms and transcript for results."
echo "Final Statistics:"
echo "  Messages Processed: [examine /order_book_tb/total_messages_processed]"
echo "  Invalid Messages: [examine /order_book_tb/invalid_messages]"
echo "  Active Bid Orders: [examine /order_book_tb/bid_orders_active]"
echo "  Active Ask Orders: [examine /order_book_tb/ask_orders_active]"
echo "  Memory Utilization: [examine /order_book_tb/memory_utilization]"
echo "  System Errors: [examine /order_book_tb/system_error]"

# Optional: Save waveform configuration
# write format wave -window .main_pane.wave.interior.cs.body.pw.wf wave.do

echo "Simulation ready. Use 'run <time>' to continue or examine waveforms."
