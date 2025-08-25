/**
 * Best Bid & Offer (BBO) Tracker Module
 * Maintains real-time best bid and ask prices and quantities
 * Provides instantaneous BBO output with zero latency
 */
module bbo_tracker
    import order_book_pkg::*;
(
    input  logic clk,
    input  logic rst_n,
    
    // Head pointer updates from bid/ask engines
    input  logic [ADDR_WIDTH-1:0] bid_head_ptr,
    input  logic                  bid_head_valid,
    input  logic [ADDR_WIDTH-1:0] ask_head_ptr,
    input  logic                  ask_head_valid,
    
    // Memory interface to read order data
    output mem_req_t    mem_req,
    input  mem_resp_t   mem_resp,
    
    // BBO outputs (continuously available)
    output bbo_t        best_bid,
    output bbo_t        best_ask,
    
    // Market status
    output logic        market_crossed,     // Bid >= Ask (unusual condition)
    output logic        spread_valid,       // Both bid and ask are valid
    output logic [PRICE_WIDTH-1:0] spread, // Ask price - Bid price
    
    // Statistics
    output logic [31:0] bbo_update_count
);

    // Internal state
    typedef enum logic [2:0] {
        IDLE,
        READ_BID,
        READ_ASK,
        UPDATE_BBO,
        WAIT_CYCLE
    } bbo_state_t;
    
    bbo_state_t state;
    
    // Current BBO registers
    bbo_t best_bid_reg, best_ask_reg;
    logic [31:0] update_counter;
    
    // Head pointer tracking
    logic [ADDR_WIDTH-1:0] current_bid_head, current_ask_head;
    logic bid_head_changed, ask_head_changed;
    logic pending_bid_update, pending_ask_update;
    
    // Memory read state
    logic reading_bid, reading_ask;
    logic [ADDR_WIDTH-1:0] read_addr;
    
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            best_bid_reg <= '0;
            best_ask_reg <= '0;
            current_bid_head <= NULL_PTR;
            current_ask_head <= NULL_PTR;
            pending_bid_update <= 1'b0;
            pending_ask_update <= 1'b0;
            update_counter <= '0;
            state <= IDLE;
            
            // Reset memory interface
            mem_req <= '0;
            reading_bid <= 1'b0;
            reading_ask <= 1'b0;
        end else begin
            // Track head pointer changes
            if (bid_head_valid && bid_head_ptr != current_bid_head) begin
                current_bid_head <= bid_head_ptr;
                pending_bid_update <= 1'b1;
            end
            
            if (ask_head_valid && ask_head_ptr != current_ask_head) begin
                current_ask_head <= ask_head_ptr;
                pending_ask_update <= 1'b1;
            end
            
            case (state)
                IDLE: begin
                    mem_req.read_en <= 1'b0;
                    mem_req.write_en <= 1'b0;
                    
                    if (pending_bid_update) begin
                        if (current_bid_head == NULL_PTR) begin
                            // No more bids
                            best_bid_reg.valid <= 1'b0;
                            pending_bid_update <= 1'b0;
                        end else begin
                            // Read the new best bid
                            mem_req.addr <= current_bid_head;
                            mem_req.read_en <= 1'b1;
                            reading_bid <= 1'b1;
                            reading_ask <= 1'b0;
                            state <= READ_BID;
                        end
                    end else if (pending_ask_update) begin
                        if (current_ask_head == NULL_PTR) begin
                            // No more asks
                            best_ask_reg.valid <= 1'b0;
                            pending_ask_update <= 1'b0;
                        end else begin
                            // Read the new best ask
                            mem_req.addr <= current_ask_head;
                            mem_req.read_en <= 1'b1;
                            reading_bid <= 1'b0;
                            reading_ask <= 1'b1;
                            state <= READ_ASK;
                        end
                    end
                end
                
                READ_BID: begin
                    mem_req.read_en <= 1'b0;
                    if (mem_resp.valid) begin
                        best_bid_reg.price <= mem_resp.data.price;
                        best_bid_reg.quantity <= mem_resp.data.quantity;
                        best_bid_reg.valid <= mem_resp.data.valid;
                        pending_bid_update <= 1'b0;
                        update_counter <= update_counter + 1;
                        state <= UPDATE_BBO;
                    end
                end
                
                READ_ASK: begin
                    mem_req.read_en <= 1'b0;
                    if (mem_resp.valid) begin
                        best_ask_reg.price <= mem_resp.data.price;
                        best_ask_reg.quantity <= mem_resp.data.quantity;
                        best_ask_reg.valid <= mem_resp.data.valid;
                        pending_ask_update <= 1'b0;
                        update_counter <= update_counter + 1;
                        state <= UPDATE_BBO;
                    end
                end
                
                UPDATE_BBO: begin
                    // Give one cycle for outputs to settle
                    state <= WAIT_CYCLE;
                end
                
                WAIT_CYCLE: begin
                    state <= IDLE;
                end
            endcase
        end
    end
    
    // Continuous output assignments
    assign best_bid = best_bid_reg;
    assign best_ask = best_ask_reg;
    assign bbo_update_count = update_counter;
    
    // Market status calculations
    assign spread_valid = best_bid_reg.valid && best_ask_reg.valid;
    assign market_crossed = spread_valid && (best_bid_reg.price >= best_ask_reg.price);
    
    // Spread calculation (with overflow protection)
    always_comb begin
        if (spread_valid) begin
            if (best_ask_reg.price >= best_bid_reg.price) begin
                spread = best_ask_reg.price - best_bid_reg.price;
            end else begin
                spread = '0;  // Crossed market
            end
        end else begin
            spread = '1;  // Invalid spread (maximum value)
        end
    end
    
    // Assertions for debugging
    `ifdef SIMULATION
        // Monitor for crossed markets
        always_ff @(posedge clk) begin
            if (market_crossed) begin
                $warning("Market crossed detected: Bid=%0d >= Ask=%0d", 
                        best_bid_reg.price, best_ask_reg.price);
            end
        end
        
        // Monitor BBO updates
        always_ff @(posedge clk) begin
            if (state == UPDATE_BBO) begin
                if (reading_bid) begin
                    $info("BBO: New best bid: Price=%0d, Qty=%0d", 
                          best_bid_reg.price, best_bid_reg.quantity);
                end else if (reading_ask) begin
                    $info("BBO: New best ask: Price=%0d, Qty=%0d", 
                          best_ask_reg.price, best_ask_reg.quantity);
                end
            end
        end
        
        // Check for invalid memory responses
        always_ff @(posedge clk) begin
            if (mem_resp.valid && !mem_resp.data.valid) begin
                $error("BBO Tracker received invalid order data from memory");
            end
        end
    `endif

endmodule
