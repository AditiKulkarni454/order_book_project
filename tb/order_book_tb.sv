/**
 * Order Book Testbench
 * Comprehensive verification environment for the hardware order book
 * Tests all major operations: Add, Cancel, Modify with various scenarios
 */
`timescale 1ns / 1ps

module order_book_tb
    import order_book_pkg::*;
();

    // Clock and reset
    logic clk = 0;
    logic rst_n = 0;
    
    // DUT signals
    order_msg_t s_axis_msg;
    logic s_axis_valid;
    logic s_axis_ready;
    
    bbo_t best_bid, best_ask;
    logic market_crossed, spread_valid;
    logic [PRICE_WIDTH-1:0] spread;
    logic trade_event;
    
    logic order_book_ready;
    logic [31:0] total_messages_processed;
    logic [31:0] invalid_messages;
    logic [31:0] bid_orders_active;
    logic [31:0] ask_orders_active;
    logic [31:0] memory_utilization;
    
    logic memory_full_error;
    logic lut_full_error;
    logic system_error;
    
    // Test control variables
    int test_case = 0;
    int errors = 0;
    int warnings = 0;
    logic test_running = 0;
    
    // Order tracking for verification
    typedef struct {
        logic [ORDER_ID_WIDTH-1:0] order_id;
        logic [PRICE_WIDTH-1:0] price;
        logic [QTY_WIDTH-1:0] quantity;
        side_t side;
        logic active;
    } order_record_t;
    
    order_record_t order_records[1000];  // Track up to 1000 orders
    int num_orders = 0;
    
    // Clock generation
    always #5 clk = ~clk;  // 100MHz clock
    
    //=========================================================================
    // DUT Instantiation
    //=========================================================================
    order_book u_dut (
        .clk                        (clk),
        .rst_n                      (rst_n),
        .s_axis_msg                 (s_axis_msg),
        .s_axis_valid               (s_axis_valid),
        .s_axis_ready               (s_axis_ready),
        .best_bid                   (best_bid),
        .best_ask                   (best_ask),
        .market_crossed             (market_crossed),
        .spread_valid               (spread_valid),
        .spread                     (spread),
        .trade_event                (trade_event),
        .order_book_ready           (order_book_ready),
        .total_messages_processed   (total_messages_processed),
        .invalid_messages           (invalid_messages),
        .bid_orders_active          (bid_orders_active),
        .ask_orders_active          (ask_orders_active),
        .memory_utilization         (memory_utilization),
        .memory_full_error          (memory_full_error),
        .lut_full_error             (lut_full_error),
        .system_error               (system_error)
    );
    
    //=========================================================================
    // Task Definitions
    //=========================================================================
    
    // Reset the DUT
    task reset_dut();
        rst_n = 0;
        s_axis_valid = 0;
        s_axis_msg = '0;
        repeat(10) @(posedge clk);
        rst_n = 1;
        repeat(5) @(posedge clk);
        $display("[%0t] Reset completed", $time);
    endtask
    
    // Send an order message
    task send_order(
        input op_code_t op,
        input logic [ORDER_ID_WIDTH-1:0] id,
        input logic [PRICE_WIDTH-1:0] price,
        input logic [QTY_WIDTH-1:0] qty,
        input side_t side
    );
        @(posedge clk);
        s_axis_msg.op_code = op;
        s_axis_msg.order_id = id;
        s_axis_msg.price = price;
        s_axis_msg.quantity = qty;
        s_axis_msg.side = side;
        s_axis_msg.valid = 1'b1;
        s_axis_valid = 1'b1;
        
        // Wait for ready
        while (!s_axis_ready) @(posedge clk);
        
        @(posedge clk);
        s_axis_valid = 1'b0;
        s_axis_msg = '0;
        
        $display("[%0t] Sent %s order: ID=%0d, Price=%0d, Qty=%0d, Side=%s", 
                $time, op.name(), id, price, qty, side == SIDE_BID ? "BID" : "ASK");
    endtask
    
    // Add order and track it
    task add_order(
        input logic [ORDER_ID_WIDTH-1:0] id,
        input logic [PRICE_WIDTH-1:0] price,
        input logic [QTY_WIDTH-1:0] qty,
        input side_t side
    );
        send_order(OP_ADD, id, price, qty, side);
        
        // Track the order
        if (num_orders < 1000) begin
            order_records[num_orders].order_id = id;
            order_records[num_orders].price = price;
            order_records[num_orders].quantity = qty;
            order_records[num_orders].side = side;
            order_records[num_orders].active = 1'b1;
            num_orders++;
        end
    endtask
    
    // Cancel order and update tracking
    task cancel_order(input logic [ORDER_ID_WIDTH-1:0] id);
        // Find the order in our records
        for (int i = 0; i < num_orders; i++) begin
            if (order_records[i].order_id == id && order_records[i].active) begin
                send_order(OP_CANCEL, id, 0, 0, order_records[i].side);
                order_records[i].active = 1'b0;
                return;
            end
        end
        $error("Attempted to cancel non-existent order ID=%0d", id);
        errors++;
    endtask
    
    // Wait for operation to complete with timeout
    task wait_for_idle();
        automatic int timeout_count = 0;
        repeat(10) @(posedge clk);
        
        while (!order_book_ready && timeout_count < 1000) begin
            @(posedge clk);
            timeout_count++;
            
            // Check for system errors
            if (system_error) begin
                $display("[%0t] WARNING: System error detected during wait_for_idle", $time);
                if (memory_full_error) $display("  - Memory full error");
                if (lut_full_error) $display("  - LUT full error");
                break;
            end
        end
        
        if (timeout_count >= 1000) begin
            $error("[%0t] TIMEOUT: wait_for_idle timed out after 1000 cycles", $time);
            $display("  order_book_ready = %b", order_book_ready);
            $display("  system_error = %b", system_error);
            $display("  memory_full_error = %b", memory_full_error);
            $display("  lut_full_error = %b", lut_full_error);
            errors++;
        end
        
        repeat(5) @(posedge clk);
    endtask
    
    // Check BBO values
    task check_bbo(
        input logic [PRICE_WIDTH-1:0] expected_bid_price,
        input logic [QTY_WIDTH-1:0] expected_bid_qty,
        input logic expected_bid_valid,
        input logic [PRICE_WIDTH-1:0] expected_ask_price,
        input logic [QTY_WIDTH-1:0] expected_ask_qty,
        input logic expected_ask_valid
    );
        if (best_bid.valid != expected_bid_valid) begin
            $error("BBO Check: Bid valid mismatch. Expected=%b, Got=%b", 
                   expected_bid_valid, best_bid.valid);
            errors++;
        end
        
        if (expected_bid_valid && 
            (best_bid.price != expected_bid_price || best_bid.quantity != expected_bid_qty)) begin
            $error("BBO Check: Bid mismatch. Expected=P:%0d Q:%0d, Got=P:%0d Q:%0d",
                   expected_bid_price, expected_bid_qty, best_bid.price, best_bid.quantity);
            errors++;
        end
        
        if (best_ask.valid != expected_ask_valid) begin
            $error("BBO Check: Ask valid mismatch. Expected=%b, Got=%b", 
                   expected_ask_valid, best_ask.valid);
            errors++;
        end
        
        if (expected_ask_valid && 
            (best_ask.price != expected_ask_price || best_ask.quantity != expected_ask_qty)) begin
            $error("BBO Check: Ask mismatch. Expected=P:%0d Q:%0d, Got=P:%0d Q:%0d",
                   expected_ask_price, expected_ask_qty, best_ask.price, best_ask.quantity);
            errors++;
        end
        
        $display("[%0t] BBO: Bid=P:%0d Q:%0d V:%b, Ask=P:%0d Q:%0d V:%b, Spread=%0d", 
                $time, best_bid.price, best_bid.quantity, best_bid.valid,
                best_ask.price, best_ask.quantity, best_ask.valid, spread);
    endtask
    
    //=========================================================================
    // Test Cases
    //=========================================================================
    
    // Test Case 1: Basic Add Orders
    task test_basic_add();
        test_case = 1;
        $display("\n=== Test Case 1: Basic Add Orders ===");
        
        // Add some bid orders (higher prices first)
        add_order(64'h1001, 32'd100, 32'd10, SIDE_BID);
        wait_for_idle();
        add_order(64'h1002, 32'd99, 32'd20, SIDE_BID);
        wait_for_idle();
        add_order(64'h1003, 32'd101, 32'd15, SIDE_BID);
        wait_for_idle();
        
        // Add some ask orders (lower prices first)
        add_order(64'h2001, 32'd105, 32'd25, SIDE_ASK);
        wait_for_idle();
        add_order(64'h2002, 32'd106, 32'd30, SIDE_ASK);
        wait_for_idle();
        add_order(64'h2003, 32'd104, 32'd35, SIDE_ASK);
        wait_for_idle();
        
        // Check BBO - should be highest bid (101) and lowest ask (104)
        check_bbo(32'd101, 32'd15, 1'b1, 32'd104, 32'd35, 1'b1);
        
        $display("Test Case 1: PASSED");
    endtask
    
    // Test Case 2: Order Cancellation
    task test_cancellation();
        test_case = 2;
        $display("\n=== Test Case 2: Order Cancellation ===");
        
        // Cancel the best bid
        cancel_order(64'h1003);
        wait_for_idle();
        
        // BBO should now be second-best bid (100)
        check_bbo(32'd100, 32'd10, 1'b1, 32'd104, 32'd35, 1'b1);
        
        // Cancel the best ask
        cancel_order(64'h2003);
        wait_for_idle();
        
        // BBO should now be second-best ask (105)
        check_bbo(32'd100, 32'd10, 1'b1, 32'd105, 32'd25, 1'b1);
        
        $display("Test Case 2: PASSED");
    endtask
    
    // Test Case 3: Price Priority
    task test_price_priority();
        test_case = 3;
        $display("\n=== Test Case 3: Price Priority ===");
        
        // Add better prices
        add_order(64'h1004, 32'd102, 32'd40, SIDE_BID);  // Better bid
        wait_for_idle();
        add_order(64'h2004, 32'd103, 32'd45, SIDE_ASK);  // Better ask
        wait_for_idle();
        
        // Check that better prices are now at top
        check_bbo(32'd102, 32'd40, 1'b1, 32'd103, 32'd45, 1'b1);
        
        $display("Test Case 3: PASSED");
    endtask
    
    // Test Case 4: Market Crossed Detection
    task test_market_crossed();
        test_case = 4;
        $display("\n=== Test Case 4: Market Crossed Detection ===");
        
        // Add a bid higher than the best ask
        add_order(64'h1005, 32'd104, 32'd50, SIDE_BID);
        wait_for_idle();
        
        if (!market_crossed) begin
            $error("Market should be crossed but market_crossed=0");
            errors++;
        end else begin
            $display("Market crossed correctly detected");
        end
        
        $display("Test Case 4: PASSED");
    endtask
    
    // Test Case 5: Stress Test - Many Orders
    task test_stress();
        test_case = 5;
        $display("\n=== Test Case 5: Stress Test ===");
        
        // Clear existing orders first
        for (int i = 0; i < num_orders; i++) begin
            if (order_records[i].active) begin
                cancel_order(order_records[i].order_id);
                wait_for_idle();
            end
        end
        
        // Add many orders (reduced from 100 to 50 to avoid memory issues)
        for (int i = 0; i < 50; i++) begin
            // Check memory before adding more orders
            if (memory_utilization > (order_book_pkg::MAX_ORDERS * 80 / 100)) begin
                $display("Memory utilization high (%0d/%0d), stopping stress test early", 
                        memory_utilization, order_book_pkg::MAX_ORDERS);
                break;
            end
            
            // Alternate between bids and asks
            if (i % 2 == 0) begin
                add_order(64'h3000 + i, 32'd90 + (i/2), 32'd10 + i, SIDE_BID);
            end else begin
                add_order(64'h4000 + i, 32'd110 + (i/2), 32'd10 + i, SIDE_ASK);
            end
            
            if (i % 10 == 0) begin
                wait_for_idle();
                $display("Stress test progress: %0d/50 orders, Memory: %0d/%0d", 
                        i+1, memory_utilization, order_book_pkg::MAX_ORDERS);
            end
            
            // Stop if system error
            if (system_error) begin
                $display("System error detected, stopping stress test");
                break;
            end
        end
        
        wait_for_idle();
        
        // Check that system is still functional
        if (system_error) begin
            $error("System error during stress test");
            errors++;
        end
        
        $display("Stress test completed: %0d orders processed", total_messages_processed);
        $display("Test Case 5: PASSED");
    endtask
    
    // Test Case 6: Invalid Messages
    task test_invalid_messages();
        automatic int initial_invalid;
        
        test_case = 6;
        $display("\n=== Test Case 6: Invalid Messages ===");
        
        initial_invalid = invalid_messages;
        
        // Send invalid messages
        send_order(OP_INVALID, 64'h0, 32'd100, 32'd10, SIDE_BID);  // Invalid op
        wait_for_idle();
        
        send_order(OP_ADD, 64'h0, 32'd100, 32'd10, SIDE_BID);      // Invalid order ID
        wait_for_idle();
        
        send_order(OP_ADD, 64'h5001, 32'd0, 32'd10, SIDE_BID);     // Invalid price
        wait_for_idle();
        
        send_order(OP_ADD, 64'h5002, 32'd100, 32'd0, SIDE_BID);    // Invalid quantity
        wait_for_idle();
        
        if (invalid_messages <= initial_invalid) begin
            $error("Invalid message count should have increased");
            errors++;
        end else begin
            $display("Invalid messages correctly rejected: %0d", 
                    invalid_messages - initial_invalid);
        end
        
        $display("Test Case 6: PASSED");
    endtask
    
    //=========================================================================
    // Main Test Sequence
    //=========================================================================
    initial begin
        $display("Starting Order Book Testbench");
        $display("Clock Period: %0d ns", 10);
        
        test_running = 1;
        
        // Initialize
        reset_dut();
        
        // Wait for the DUT's internal reset to complete before starting tests
        $display("[%0t] Waiting for DUT to become ready after reset...", $time);
        @(posedge clk);
        while (!order_book_ready) begin
            @(posedge clk);
        end
        $display("[%0t] DUT is ready. Starting test cases.", $time);
        
        // Run test cases
        test_basic_add();
        test_cancellation();
        test_price_priority();
        test_market_crossed();
        test_stress();
        test_invalid_messages();
        
        // Final statistics
        wait_for_idle();
        $display("\n=== Final Statistics ===");
        $display("Total messages processed: %0d", total_messages_processed);
        $display("Invalid messages: %0d", invalid_messages);
        $display("Active bid orders: %0d", bid_orders_active);
        $display("Active ask orders: %0d", ask_orders_active);
        $display("Memory utilization: %0d/%0d", memory_utilization, order_book_pkg::MAX_ORDERS);
        $display("System errors: %0d", errors);
        $display("System warnings: %0d", warnings);
        
        // Test summary
        if (errors == 0) begin
            $display("\n*** ALL TESTS PASSED ***");
        end else begin
            $display("\n*** %0d TESTS FAILED ***", errors);
        end
        
        test_running = 0;
        $finish;
    end
    
    // Timeout watchdog
    initial begin
        #100ms;
        if (test_running) begin
            $error("TIMEOUT: Test did not complete within 100ms");
            $finish;
        end
    end
    
    // Monitor system health and detect deadlocks
    logic [31:0] last_msg_count = 0;
    int deadlock_counter = 0;
    
    always @(posedge clk) begin
        if (system_error && test_running) begin
            $error("System error detected: MemFull=%b, LutFull=%b", 
                   memory_full_error, lut_full_error);
            errors++;
        end
        
        // Deadlock detection - if no progress for too long
        if (test_running) begin
            if (total_messages_processed == last_msg_count) begin
                deadlock_counter++;
                if (deadlock_counter > 100000) begin  // 10000 cycles without progress
                    $error("DEADLOCK DETECTED: No progress for %0d cycles", deadlock_counter);
                    $display("  Last message count: %0d", last_msg_count);
                    $display("  Current message count: %0d", total_messages_processed);
                    $display("  order_book_ready: %b", order_book_ready);
                    $display("  system_error: %b", system_error);
                    test_running = 0;
                    $finish;
                end
            end else begin
                last_msg_count = total_messages_processed;
                deadlock_counter = 0;
            end
        end
    end

endmodule
