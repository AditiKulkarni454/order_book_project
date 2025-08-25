/**
 * High-Throughput Hardware Order Book
 * Top-level module integrating all components for real-time order book maintenance
 * Processes Add, Cancel, and Modify operations with extremely low latency
 */
module order_book
    import order_book_pkg::*;
(
    input  logic clk,
    input  logic rst_n,
    
    // Input stream interface (from UDP parser)
    input  order_msg_t  s_axis_msg,
    input  logic        s_axis_valid,
    output logic        s_axis_ready,
    
    // Best Bid & Offer outputs (continuously available)
    output bbo_t        best_bid,
    output bbo_t        best_ask,
    
    // Market status outputs
    output logic        market_crossed,
    output logic        spread_valid,
    output logic [PRICE_WIDTH-1:0] spread,
    
    // Optional trade event (future enhancement)
    output logic        trade_event,
    
    // Status and statistics
    output logic        order_book_ready,
    output logic [31:0] total_messages_processed,
    output logic [31:0] invalid_messages,
    output logic [31:0] bid_orders_active,
    output logic [31:0] ask_orders_active,
    output logic [31:0] memory_utilization,
    
    // Error and debug signals
    output logic        memory_full_error,
    output logic        lut_full_error,
    output logic        system_error
);

    // Internal signals for message decoder
    order_msg_t bid_msg, ask_msg;
    logic bid_msg_valid, ask_msg_valid;
    logic bid_msg_ready, ask_msg_ready;
    logic decoder_busy;
    logic [31:0] msg_count, invalid_msg_count;
    
    // Memory manager signals
    logic mem_alloc_req_bid, mem_alloc_req_ask;
    logic mem_alloc_ack_bid, mem_alloc_ack_ask;
    logic [ADDR_WIDTH-1:0] mem_alloc_addr_bid, mem_alloc_addr_ask;
    
    logic mem_dealloc_req_bid, mem_dealloc_req_ask;
    logic [ADDR_WIDTH-1:0] mem_dealloc_addr_bid, mem_dealloc_addr_ask;
    logic mem_dealloc_ack_bid, mem_dealloc_ack_ask;
    
    mem_req_t mem_req_bid, mem_req_ask, mem_req_bbo;
    mem_resp_t mem_resp_bid, mem_resp_ask, mem_resp_bbo;
    
    logic memory_full;
    logic [ADDR_WIDTH-1:0] free_count;
    
    // Order ID LUT signals
    logic [ORDER_ID_WIDTH-1:0] lut_lookup_id_bid, lut_lookup_id_ask;
    logic lut_lookup_req_bid, lut_lookup_req_ask;
    logic [ADDR_WIDTH-1:0] lut_lookup_addr_bid, lut_lookup_addr_ask;
    logic lut_lookup_found_bid, lut_lookup_found_ask;
    logic lut_lookup_ack_bid, lut_lookup_ack_ask;
    
    logic [ORDER_ID_WIDTH-1:0] lut_insert_id_bid, lut_insert_id_ask;
    logic [ADDR_WIDTH-1:0] lut_insert_addr_bid, lut_insert_addr_ask;
    logic lut_insert_req_bid, lut_insert_req_ask;
    logic lut_insert_ack_bid, lut_insert_ack_ask;
    logic lut_insert_full_bid, lut_insert_full_ask;
    
    logic [ORDER_ID_WIDTH-1:0] lut_delete_id_bid, lut_delete_id_ask;
    logic lut_delete_req_bid, lut_delete_req_ask;
    logic lut_delete_ack_bid, lut_delete_ack_ask;
    
    logic [ADDR_WIDTH-1:0] lut_entries_count;
    logic lut_reset_done;
    
    // BBO tracker signals
    logic [ADDR_WIDTH-1:0] bid_head_ptr, ask_head_ptr;
    logic bid_head_valid, ask_head_valid;
    logic [31:0] bbo_update_count;
    
    // Order engine statistics
    logic [31:0] bid_orders_processed, ask_orders_processed;
    
    // Arbitration for shared resources
    logic mem_req_arb_grant_bid, mem_req_arb_grant_ask, mem_req_arb_grant_bbo;
    logic lut_arb_grant_bid, lut_arb_grant_ask;
    
    //=========================================================================
    // Message Decoder - Routes incoming messages to bid/ask engines
    //=========================================================================
    message_decoder u_message_decoder (
        .clk                (clk),
        .rst_n              (rst_n),
        .s_axis_msg         (s_axis_msg),
        .s_axis_valid       (s_axis_valid),
        .s_axis_ready       (s_axis_ready),
        .bid_msg            (bid_msg),
        .bid_msg_valid      (bid_msg_valid),
        .bid_msg_ready      (bid_msg_ready),
        .ask_msg            (ask_msg),
        .ask_msg_valid      (ask_msg_valid),
        .ask_msg_ready      (ask_msg_ready),
        .msg_count          (msg_count),
        .invalid_msg_count  (invalid_msg_count),
        .decoder_busy       (decoder_busy)
    );
    
    // Memory manager shared signals
    logic mem_manager_alloc_ack;
    logic [ADDR_WIDTH-1:0] mem_manager_alloc_addr;
    logic mem_manager_dealloc_ack;
    logic memory_manager_reset_done;
    
    //=========================================================================
    // Memory Manager - Manages order storage and free list
    //=========================================================================
    memory_manager u_memory_manager (
        .clk            (clk),
        .rst_n          (rst_n),
        .alloc_req      (mem_alloc_req_bid || mem_alloc_req_ask),
        .alloc_ack      (mem_manager_alloc_ack),
        .alloc_addr     (mem_manager_alloc_addr),
        .dealloc_req    (mem_dealloc_req_bid || mem_dealloc_req_ask),
        .dealloc_addr   (mem_dealloc_req_bid ? mem_dealloc_addr_bid : mem_dealloc_addr_ask),
        .dealloc_ack    (mem_manager_dealloc_ack),
        .mem_req        (mem_req_arb_grant_bid ? mem_req_bid : 
                        mem_req_arb_grant_ask ? mem_req_ask : mem_req_bbo),
        .mem_resp       (mem_resp_bid),  // All engines get same response
        .memory_full    (memory_full),
        .free_count     (free_count),
        .reset_done     (memory_manager_reset_done)
    );
    
    // Memory allocation arbitration (simple priority: bid > ask)
    always_comb begin
        if (mem_alloc_req_bid) begin
            mem_alloc_ack_bid = mem_manager_alloc_ack;
            mem_alloc_ack_ask = 1'b0;
            mem_alloc_addr_bid = mem_manager_alloc_addr;
            mem_alloc_addr_ask = '0;
        end else if (mem_alloc_req_ask) begin
            mem_alloc_ack_bid = 1'b0;
            mem_alloc_ack_ask = mem_manager_alloc_ack;
            mem_alloc_addr_bid = '0;
            mem_alloc_addr_ask = mem_manager_alloc_addr;
        end else begin
            mem_alloc_ack_bid = 1'b0;
            mem_alloc_ack_ask = 1'b0;
            mem_alloc_addr_bid = '0;
            mem_alloc_addr_ask = '0;
        end
        
        if (mem_dealloc_req_bid) begin
            mem_dealloc_ack_bid = mem_manager_dealloc_ack;
            mem_dealloc_ack_ask = 1'b0;
        end else if (mem_dealloc_req_ask) begin
            mem_dealloc_ack_bid = 1'b0;
            mem_dealloc_ack_ask = mem_manager_dealloc_ack;
        end else begin
            mem_dealloc_ack_bid = 1'b0;
            mem_dealloc_ack_ask = 1'b0;
        end
    end
    
    // Memory request arbitration (priority: bid > ask > bbo)
    always_comb begin
        mem_req_arb_grant_bid = (mem_req_bid.read_en || mem_req_bid.write_en);
        mem_req_arb_grant_ask = (mem_req_ask.read_en || mem_req_ask.write_en) && 
                               !mem_req_arb_grant_bid;
        mem_req_arb_grant_bbo = (mem_req_bbo.read_en || mem_req_bbo.write_en) && 
                               !mem_req_arb_grant_bid && !mem_req_arb_grant_ask;
        
        // Broadcast memory response to all requesters
        mem_resp_ask = mem_resp_bid;
        mem_resp_bbo = mem_resp_bid;
    end
    
    //=========================================================================
    // Order ID Lookup Tables - Separate LUTs for bid and ask sides
    //=========================================================================
    order_id_lut u_bid_lut (
        .clk                (clk),
        .rst_n              (rst_n),
        .lookup_order_id    (lut_lookup_id_bid),
        .lookup_req         (lut_lookup_req_bid),
        .lookup_addr        (lut_lookup_addr_bid),
        .lookup_found       (lut_lookup_found_bid),
        .lookup_ack         (lut_lookup_ack_bid),
        .insert_order_id    (lut_insert_id_bid),
        .insert_addr        (lut_insert_addr_bid),
        .insert_req         (lut_insert_req_bid),
        .insert_ack         (lut_insert_ack_bid),
        .insert_full        (lut_insert_full_bid),
        .delete_order_id    (lut_delete_id_bid),
        .delete_req         (lut_delete_req_bid),
        .delete_ack         (lut_delete_ack_bid),
        .delete_found       (),
        .entries_count      (),
        .reset_done         (lut_reset_done)
    );
    
    order_id_lut u_ask_lut (
        .clk                (clk),
        .rst_n              (rst_n),
        .lookup_order_id    (lut_lookup_id_ask),
        .lookup_req         (lut_lookup_req_ask),
        .lookup_addr        (lut_lookup_addr_ask),
        .lookup_found       (lut_lookup_found_ask),
        .lookup_ack         (lut_lookup_ack_ask),
        .insert_order_id    (lut_insert_id_ask),
        .insert_addr        (lut_insert_addr_ask),
        .insert_req         (lut_insert_req_ask),
        .insert_ack         (lut_insert_ack_ask),
        .insert_full        (lut_insert_full_ask),
        .delete_order_id    (lut_delete_id_ask),
        .delete_req         (lut_delete_req_ask),
        .delete_ack         (lut_delete_ack_ask),
        .delete_found       (),
        .entries_count      (lut_entries_count),
        .reset_done         ()  // We only need one LUT to be ready
    );
    
    //=========================================================================
    // Bid Engine - Handles buy orders (highest price first)
    //=========================================================================
    order_engine #(.IS_BID_SIDE(1'b1)) u_bid_engine (
        .clk                (clk),
        .rst_n              (rst_n),
        .msg_in             (bid_msg),
        .msg_valid          (bid_msg_valid),
        .msg_ready          (bid_msg_ready),
        .mem_alloc_req      (mem_alloc_req_bid),
        .mem_alloc_ack      (mem_alloc_ack_bid),
        .mem_alloc_addr     (mem_alloc_addr_bid),
        .mem_dealloc_req    (mem_dealloc_req_bid),
        .mem_dealloc_addr   (mem_dealloc_addr_bid),
        .mem_dealloc_ack    (mem_dealloc_ack_bid),
        .mem_req            (mem_req_bid),
        .mem_resp           (mem_resp_bid),
        .lut_lookup_id      (lut_lookup_id_bid),
        .lut_lookup_req     (lut_lookup_req_bid),
        .lut_lookup_addr    (lut_lookup_addr_bid),
        .lut_lookup_found   (lut_lookup_found_bid),
        .lut_lookup_ack     (lut_lookup_ack_bid),
        .lut_insert_id      (lut_insert_id_bid),
        .lut_insert_addr    (lut_insert_addr_bid),
        .lut_insert_req     (lut_insert_req_bid),
        .lut_insert_ack     (lut_insert_ack_bid),
        .lut_delete_id      (lut_delete_id_bid),
        .lut_delete_req     (lut_delete_req_bid),
        .lut_delete_ack     (lut_delete_ack_bid),
        .head_ptr           (bid_head_ptr),
        .head_ptr_valid     (bid_head_valid),
        .orders_processed   (bid_orders_processed),
        .orders_active      (bid_orders_active)
    );
    
    //=========================================================================
    // Ask Engine - Handles sell orders (lowest price first)
    //=========================================================================
    order_engine #(.IS_BID_SIDE(1'b0)) u_ask_engine (
        .clk                (clk),
        .rst_n              (rst_n),
        .msg_in             (ask_msg),
        .msg_valid          (ask_msg_valid),
        .msg_ready          (ask_msg_ready),
        .mem_alloc_req      (mem_alloc_req_ask),
        .mem_alloc_ack      (mem_alloc_ack_ask),
        .mem_alloc_addr     (mem_alloc_addr_ask),
        .mem_dealloc_req    (mem_dealloc_req_ask),
        .mem_dealloc_addr   (mem_dealloc_addr_ask),
        .mem_dealloc_ack    (mem_dealloc_ack_ask),
        .mem_req            (mem_req_ask),
        .mem_resp           (mem_resp_ask),
        .lut_lookup_id      (lut_lookup_id_ask),
        .lut_lookup_req     (lut_lookup_req_ask),
        .lut_lookup_addr    (lut_lookup_addr_ask),
        .lut_lookup_found   (lut_lookup_found_ask),
        .lut_lookup_ack     (lut_lookup_ack_ask),
        .lut_insert_id      (lut_insert_id_ask),
        .lut_insert_addr    (lut_insert_addr_ask),
        .lut_insert_req     (lut_insert_req_ask),
        .lut_insert_ack     (lut_insert_ack_ask),
        .lut_delete_id      (lut_delete_id_ask),
        .lut_delete_req     (lut_delete_req_ask),
        .lut_delete_ack     (lut_delete_ack_ask),
        .head_ptr           (ask_head_ptr),
        .head_ptr_valid     (ask_head_valid),
        .orders_processed   (ask_orders_processed),
        .orders_active      (ask_orders_active)
    );
    
    //=========================================================================
    // BBO Tracker - Maintains real-time best bid and offer
    //=========================================================================
    bbo_tracker u_bbo_tracker (
        .clk                (clk),
        .rst_n              (rst_n),
        .bid_head_ptr       (bid_head_ptr),
        .bid_head_valid     (bid_head_valid),
        .ask_head_ptr       (ask_head_ptr),
        .ask_head_valid     (ask_head_valid),
        .mem_req            (mem_req_bbo),
        .mem_resp           (mem_resp_bbo),
        .best_bid           (best_bid),
        .best_ask           (best_ask),
        .market_crossed     (market_crossed),
        .spread_valid       (spread_valid),
        .spread             (spread),
        .bbo_update_count   (bbo_update_count)
    );
    
    //=========================================================================
    // Output assignments and status generation
    //=========================================================================
    assign total_messages_processed = msg_count;
    assign invalid_messages = invalid_msg_count;
    assign memory_utilization = MAX_ORDERS - free_count;
    
    assign memory_full_error = memory_full && memory_manager_reset_done;
    assign lut_full_error = lut_insert_full_bid || lut_insert_full_ask;
    assign system_error = (memory_full_error || lut_full_error) && memory_manager_reset_done && lut_reset_done;
    
    assign order_book_ready = !decoder_busy && !system_error && memory_manager_reset_done && lut_reset_done;
    assign trade_event = 1'b0;  // Future enhancement for trade detection
    
    // Assertions for system health monitoring
    `ifdef SIMULATION
        // Monitor system performance
        always_ff @(posedge clk) begin
            if (total_messages_processed > 0 && (total_messages_processed % 1000 == 0)) begin
                $info("Order Book Stats: Processed=%0d, Invalid=%0d, BidActive=%0d, AskActive=%0d", 
                      total_messages_processed, invalid_messages, 
                      bid_orders_active, ask_orders_active);
                $info("Memory: Used=%0d/%0d, BBO Updates=%0d", 
                      memory_utilization, MAX_ORDERS, bbo_update_count);
            end
        end
        
        // Monitor for system errors
        always_ff @(posedge clk) begin
            if (system_error) begin
                $error("SYSTEM ERROR: MemFull=%b, LutFull=%b", 
                       memory_full_error, lut_full_error);
            end
        end
        
        // Monitor BBO validity
        always_ff @(posedge clk) begin
            if (best_bid.valid && best_ask.valid && market_crossed) begin
                $warning("Market crossed: Bid=%0d >= Ask=%0d", 
                        best_bid.price, best_ask.price);
            end
        end
    `endif

endmodule
