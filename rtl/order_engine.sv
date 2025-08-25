/**
 * Order Engine Module
 * Core logic for maintaining sorted linked lists of orders
 * Handles Add, Cancel, and Modify operations for either bid or ask side
 */
module order_engine
    import order_book_pkg::*;
#(
    parameter bit IS_BID_SIDE = 1'b1  // 1 for bid side, 0 for ask side
)(
    input  logic clk,
    input  logic rst_n,
    
    // Input message interface
    input  order_msg_t  msg_in,
    input  logic        msg_valid,
    output logic        msg_ready,
    
    // Memory manager interface
    output logic        mem_alloc_req,
    input  logic        mem_alloc_ack,
    input  logic [ADDR_WIDTH-1:0] mem_alloc_addr,
    
    output logic        mem_dealloc_req,
    output logic [ADDR_WIDTH-1:0] mem_dealloc_addr,
    input  logic        mem_dealloc_ack,
    
    // Order memory interface
    output mem_req_t    mem_req,
    input  mem_resp_t   mem_resp,
    
    // Order ID LUT interface
    output logic [ORDER_ID_WIDTH-1:0] lut_lookup_id,
    output logic                      lut_lookup_req,
    input  logic [ADDR_WIDTH-1:0]     lut_lookup_addr,
    input  logic                      lut_lookup_found,
    input  logic                      lut_lookup_ack,
    
    output logic [ORDER_ID_WIDTH-1:0] lut_insert_id,
    output logic [ADDR_WIDTH-1:0]     lut_insert_addr,
    output logic                      lut_insert_req,
    input  logic                      lut_insert_ack,
    
    output logic [ORDER_ID_WIDTH-1:0] lut_delete_id,
    output logic                      lut_delete_req,
    input  logic                      lut_delete_ack,
    
    // Head pointer output (for BBO tracker)
    output logic [ADDR_WIDTH-1:0] head_ptr,
    output logic                  head_ptr_valid,
    
    // Statistics
    output logic [31:0] orders_processed,
    output logic [31:0] orders_active
);

    // State machine for order processing
    typedef enum logic [4:0] {
        IDLE,
        ADD_ALLOC_MEM,
        ADD_SEARCH_INSERT,
        ADD_READ_CURRENT,
        ADD_READ_NEXT,
        ADD_UPDATE_LINKS,
        ADD_UPDATE_LUT,
        CANCEL_LOOKUP,
        CANCEL_READ_ORDER,
        CANCEL_READ_PREV,
        CANCEL_READ_NEXT,
        CANCEL_UPDATE_LINKS,
        CANCEL_DEALLOC,
        CANCEL_DELETE_LUT,
        MODIFY_CANCEL,
        MODIFY_ADD,
        OPERATION_DONE,
        ERROR_STATE
    } engine_state_t;
    
    engine_state_t state;
    
    // Working registers
    order_msg_t current_msg;
    logic [ADDR_WIDTH-1:0] head_ptr_reg;
    logic [ADDR_WIDTH-1:0] current_addr, prev_addr, next_addr;
    logic [ADDR_WIDTH-1:0] new_order_addr;
    order_node_t current_node, prev_node, next_node, new_node;
    logic [31:0] processed_count, active_count;
    
    // Pipeline control
    logic operation_complete;
    logic [2:0] read_pipeline_stage;
    
    // Price comparison function (depends on bid/ask side)
    function automatic logic price_less_than(
        input logic [PRICE_WIDTH-1:0] price1,
        input logic [PRICE_WIDTH-1:0] price2
    );
        if (IS_BID_SIDE) begin
            // For bids: higher price has priority (reverse order)
            return price1 < price2;
        end else begin
            // For asks: lower price has priority (normal order)
            return price1 < price2;
        end
    endfunction
    
    function automatic logic should_insert_before(
        input logic [PRICE_WIDTH-1:0] new_price,
        input logic [PRICE_WIDTH-1:0] current_price
    );
        if (IS_BID_SIDE) begin
            // For bids: insert if new price is higher
            return new_price > current_price;
        end else begin
            // For asks: insert if new price is lower
            return new_price < current_price;
        end
    endfunction
    
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            head_ptr_reg <= NULL_PTR;
            current_msg <= '0;
            processed_count <= '0;
            active_count <= '0;
            operation_complete <= 1'b0;
            read_pipeline_stage <= '0;
            
            // Reset all control signals
            msg_ready <= 1'b1;
            mem_alloc_req <= 1'b0;
            mem_dealloc_req <= 1'b0;
            mem_req <= '0;
            lut_lookup_req <= 1'b0;
            lut_insert_req <= 1'b0;
            lut_delete_req <= 1'b0;
            head_ptr_valid <= 1'b0;
            
            // Working registers
            current_addr <= NULL_PTR;
            prev_addr <= NULL_PTR;
            next_addr <= NULL_PTR;
            new_order_addr <= NULL_PTR;
        end else begin
            // Default values
            operation_complete <= 1'b0;
            mem_alloc_req <= 1'b0;
            mem_dealloc_req <= 1'b0;
            mem_req.read_en <= 1'b0;
            mem_req.write_en <= 1'b0;
            lut_lookup_req <= 1'b0;
            lut_insert_req <= 1'b0;
            lut_delete_req <= 1'b0;
            
            case (state)
                IDLE: begin
                    msg_ready <= 1'b1;
                    if (msg_valid && msg_ready) begin
                        current_msg <= msg_in;
                        msg_ready <= 1'b0;
                        processed_count <= processed_count + 1;
                        
                        case (msg_in.op_code)
                            OP_ADD: begin
                                state <= ADD_ALLOC_MEM;
                            end
                            OP_CANCEL: begin
                                state <= CANCEL_LOOKUP;
                            end
                            OP_MODIFY: begin
                                state <= MODIFY_CANCEL;
                            end
                            default: begin
                                state <= ERROR_STATE;
                            end
                        endcase
                    end
                end
                
                // ADD ORDER FLOW
                ADD_ALLOC_MEM: begin
                    mem_alloc_req <= 1'b1;
                    if (mem_alloc_ack) begin
                        new_order_addr <= mem_alloc_addr;
                        current_addr <= head_ptr_reg;
                        prev_addr <= NULL_PTR;
                        state <= ADD_SEARCH_INSERT;
                    end
                end
                
                ADD_SEARCH_INSERT: begin
                    if (current_addr == NULL_PTR) begin
                        // Insert at end of list (or as first element)
                        new_node.order_id <= current_msg.order_id;
                        new_node.price <= current_msg.price;
                        new_node.quantity <= current_msg.quantity;
                        new_node.next_ptr <= NULL_PTR;
                        new_node.prev_ptr <= prev_addr;
                        new_node.valid <= 1'b1;
                        
                        if (prev_addr == NULL_PTR) begin
                            // First element in list
                            head_ptr_reg <= new_order_addr;
                            head_ptr_valid <= 1'b1;
                        end
                        
                        state <= ADD_UPDATE_LINKS;
                    end else begin
                        // Read current node to compare prices
                        mem_req.addr <= current_addr;
                        mem_req.read_en <= 1'b1;
                        state <= ADD_READ_CURRENT;
                    end
                end
                
                ADD_READ_CURRENT: begin
                    if (mem_resp.valid) begin
                        current_node <= mem_resp.data;
                        
                        if (should_insert_before(current_msg.price, mem_resp.data.price)) begin
                            // Insert before current node
                            new_node.order_id <= current_msg.order_id;
                            new_node.price <= current_msg.price;
                            new_node.quantity <= current_msg.quantity;
                            new_node.next_ptr <= current_addr;
                            new_node.prev_ptr <= prev_addr;
                            new_node.valid <= 1'b1;
                            
                            if (prev_addr == NULL_PTR) begin
                                // Inserting at head
                                head_ptr_reg <= new_order_addr;
                                head_ptr_valid <= 1'b1;
                            end
                            
                            state <= ADD_UPDATE_LINKS;
                        end else begin
                            // Continue searching
                            prev_addr <= current_addr;
                            current_addr <= mem_resp.data.next_ptr;
                            state <= ADD_SEARCH_INSERT;
                        end
                    end
                end
                
                ADD_UPDATE_LINKS: begin
                    // Write the new order node
                    mem_req.addr <= new_order_addr;
                    mem_req.data <= new_node;
                    mem_req.write_en <= 1'b1;
                    
                    // Update previous node's next pointer if it exists
                    if (prev_addr != NULL_PTR) begin
                        prev_node <= current_node;  // We'll need to update this
                        prev_node.next_ptr <= new_order_addr;
                    end
                    
                    // Update current node's prev pointer if it exists
                    if (current_addr != NULL_PTR) begin
                        current_node.prev_ptr <= new_order_addr;
                    end
                    
                    active_count <= active_count + 1;
                    state <= ADD_UPDATE_LUT;
                end
                
                ADD_UPDATE_LUT: begin
                    lut_insert_id <= current_msg.order_id;
                    lut_insert_addr <= new_order_addr;
                    lut_insert_req <= 1'b1;
                    
                    if (lut_insert_ack) begin
                        state <= OPERATION_DONE;
                    end
                end
                
                // CANCEL ORDER FLOW
                CANCEL_LOOKUP: begin
                    lut_lookup_id <= current_msg.order_id;
                    lut_lookup_req <= 1'b1;
                    
                    if (lut_lookup_ack) begin
                        if (lut_lookup_found) begin
                            current_addr <= lut_lookup_addr;
                            state <= CANCEL_READ_ORDER;
                        end else begin
                            // Order not found, complete operation
                            state <= OPERATION_DONE;
                        end
                    end
                end
                
                CANCEL_READ_ORDER: begin
                    mem_req.addr <= current_addr;
                    mem_req.read_en <= 1'b1;
                    
                    if (mem_resp.valid) begin
                        current_node <= mem_resp.data;
                        prev_addr <= mem_resp.data.prev_ptr;
                        next_addr <= mem_resp.data.next_ptr;
                        state <= CANCEL_UPDATE_LINKS;
                    end
                end
                
                CANCEL_UPDATE_LINKS: begin
                    // Update head pointer if cancelling head
                    if (current_addr == head_ptr_reg) begin
                        head_ptr_reg <= next_addr;
                        head_ptr_valid <= 1'b1;
                    end
                    
                    // Update previous node's next pointer
                    if (prev_addr != NULL_PTR) begin
                        mem_req.addr <= prev_addr;
                        mem_req.read_en <= 1'b1;
                        read_pipeline_stage <= 3'd1;
                    end else if (next_addr != NULL_PTR) begin
                        // Update next node's prev pointer
                        mem_req.addr <= next_addr;
                        mem_req.read_en <= 1'b1;
                        read_pipeline_stage <= 3'd2;
                    end else begin
                        // No links to update
                        state <= CANCEL_DEALLOC;
                    end
                end
                
                CANCEL_DEALLOC: begin
                    mem_dealloc_addr <= current_addr;
                    mem_dealloc_req <= 1'b1;
                    
                    if (mem_dealloc_ack) begin
                        active_count <= active_count - 1;
                        state <= CANCEL_DELETE_LUT;
                    end
                end
                
                CANCEL_DELETE_LUT: begin
                    lut_delete_id <= current_msg.order_id;
                    lut_delete_req <= 1'b1;
                    
                    if (lut_delete_ack) begin
                        state <= OPERATION_DONE;
                    end
                end
                
                // MODIFY ORDER FLOW (Cancel + Add)
                MODIFY_CANCEL: begin
                    // First cancel the existing order
                    lut_lookup_id <= current_msg.order_id;
                    lut_lookup_req <= 1'b1;
                    
                    if (lut_lookup_ack) begin
                        if (lut_lookup_found) begin
                            current_addr <= lut_lookup_addr;
                            state <= CANCEL_READ_ORDER;  // Reuse cancel logic
                        end else begin
                            // Order not found, treat as add
                            state <= ADD_ALLOC_MEM;
                        end
                    end
                end
                
                OPERATION_DONE: begin
                    operation_complete <= 1'b1;
                    state <= IDLE;
                end
                
                ERROR_STATE: begin
                    // Stay in error state until reset
                    $error("Order engine entered error state with message: %p", current_msg);
                end
                
                default: begin
                    state <= ERROR_STATE;
                end
            endcase
            
            // Handle memory read pipeline for link updates
            if (read_pipeline_stage > 0) begin
                if (mem_resp.valid) begin
                    case (read_pipeline_stage)
                        3'd1: begin // Update previous node
                            prev_node <= mem_resp.data;
                            prev_node.next_ptr <= next_addr;
                            mem_req.addr <= prev_addr;
                            mem_req.data <= prev_node;
                            mem_req.write_en <= 1'b1;
                            
                            if (next_addr != NULL_PTR) begin
                                read_pipeline_stage <= 3'd2;
                            end else begin
                                read_pipeline_stage <= 3'd0;
                                state <= CANCEL_DEALLOC;
                            end
                        end
                        
                        3'd2: begin // Update next node
                            if (read_pipeline_stage == 3'd2) begin
                                mem_req.addr <= next_addr;
                                mem_req.read_en <= 1'b1;
                                read_pipeline_stage <= 3'd3;
                            end else begin
                                next_node <= mem_resp.data;
                                next_node.prev_ptr <= prev_addr;
                                mem_req.addr <= next_addr;
                                mem_req.data <= next_node;
                                mem_req.write_en <= 1'b1;
                                read_pipeline_stage <= 3'd0;
                                state <= CANCEL_DEALLOC;
                            end
                        end
                    endcase
                end
            end
        end
    end
    
    // Continuous assignments
    assign head_ptr = head_ptr_reg;
    assign orders_processed = processed_count;
    assign orders_active = active_count;
    
    // Assertions for debugging
    `ifdef SIMULATION
        // Monitor state transitions
        always_ff @(posedge clk) begin
            if (state == OPERATION_DONE) begin
                case (current_msg.op_code)
                    OP_ADD: $info("%s: Added order ID=%0d, Price=%0d, Qty=%0d", 
                                IS_BID_SIDE ? "BID" : "ASK", 
                                current_msg.order_id, current_msg.price, current_msg.quantity);
                    OP_CANCEL: $info("%s: Cancelled order ID=%0d", 
                                    IS_BID_SIDE ? "BID" : "ASK", current_msg.order_id);
                    OP_MODIFY: $info("%s: Modified order ID=%0d", 
                                    IS_BID_SIDE ? "BID" : "ASK", current_msg.order_id);
                endcase
            end
        end
        
        // Check for memory corruption
        always_ff @(posedge clk) begin
            if (mem_resp.valid && mem_resp.data.valid) begin
                if (mem_resp.data.next_ptr >= MAX_ORDERS && mem_resp.data.next_ptr != NULL_PTR) begin
                    $error("Invalid next pointer detected: %0d", mem_resp.data.next_ptr);
                end
                if (mem_resp.data.prev_ptr >= MAX_ORDERS && mem_resp.data.prev_ptr != NULL_PTR) begin
                    $error("Invalid prev pointer detected: %0d", mem_resp.data.prev_ptr);
                end
            end
        end
        
        // Monitor head pointer updates
        always_ff @(posedge clk) begin
            if (head_ptr_valid && $changed(head_ptr_reg)) begin
                $info("%s: Head pointer updated to %0d", 
                      IS_BID_SIDE ? "BID" : "ASK", head_ptr_reg);
            end
        end
    `endif

endmodule
