/**
 * Memory Manager Module
 * Manages the main order BRAM and maintains a free list of available addresses
 * Provides allocation and deallocation services for order storage
 */
module memory_manager
    import order_book_pkg::*;
(
    input  logic clk,
    input  logic rst_n,
    
    // Memory allocation interface
    input  logic        alloc_req,          // Request to allocate memory
    output logic        alloc_ack,          // Allocation acknowledgment
    output logic [ADDR_WIDTH-1:0] alloc_addr, // Allocated address
    
    // Memory deallocation interface  
    input  logic        dealloc_req,        // Request to deallocate memory
    input  logic [ADDR_WIDTH-1:0] dealloc_addr, // Address to deallocate
    output logic        dealloc_ack,        // Deallocation acknowledgment
    
    // Order memory interface (to/from order engines)
    input  mem_req_t    mem_req,            // Memory request from engines
    output mem_resp_t   mem_resp,           // Memory response to engines
    
    // Status outputs
    output logic        memory_full,        // No free addresses available
    output logic [COUNT_WIDTH-1:0] free_count, // Number of free addresses
    output logic        reset_done          // Memory initialization is complete
);

    // Main order memory - dual port BRAM
    order_node_t order_memory [MAX_ORDERS-1:0];
    
    // Free list - implemented as a FIFO using BRAM
    logic [ADDR_WIDTH-1:0] free_list [MAX_ORDERS-1:0];
    logic [ADDR_WIDTH-1:0] free_head, free_tail;
    logic [COUNT_WIDTH-1:0] free_count_reg;
    
    // Memory request pipeline registers
    mem_req_t  mem_req_reg;
    mem_resp_t mem_resp_reg;
    logic      mem_req_valid;
    
    // Initialize free list on reset
    // Reset state machine
    typedef enum logic [1:0] {
        RESET_IDLE,
        RESET_INIT,
        RESET_DONE
    } reset_state_t;
    
    reset_state_t reset_state;
    logic [$clog2(MAX_ORDERS)-1:0] init_counter;
    
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            // Reset control signals
            free_head <= 0;
            free_tail <= MAX_ORDERS - 1;
            free_count_reg <= '0;  // Start at 0, will be set appropriately below
            
            // Reset pipeline registers
            mem_req_reg <= '0;
            mem_resp_reg <= '0;
            mem_req_valid <= 1'b0;
            
            alloc_ack <= 1'b0;
            dealloc_ack <= 1'b0;
            
            // Reset state machine
            `ifdef SIMULATION
                // Fast initialization in simulation: clear memory and populate free list in one go
                free_count_reg <= MAX_ORDERS[COUNT_WIDTH-1:0];
                for (int i = 0; i < MAX_ORDERS; i++) begin
                    free_list[i] <= i[ADDR_WIDTH-1:0];
                    order_memory[i] <= '0;
                end
                reset_state <= RESET_DONE;
                init_counter <= '0;
            `else
                reset_state <= RESET_INIT;
                init_counter <= 0;
            `endif
        end else begin
            // Default acknowledgments
            alloc_ack <= 1'b0;
            dealloc_ack <= 1'b0;
            
            // Handle reset state machine
            case (reset_state)
                RESET_INIT: begin
                    // Initialize one entry per clock cycle
                    free_list[init_counter] <= init_counter;
                    order_memory[init_counter] <= '0;
                    
                    if (init_counter == MAX_ORDERS - 1) begin
                        reset_state <= RESET_DONE;
                        free_count_reg <= MAX_ORDERS[COUNT_WIDTH-1:0];  // Now set to full count
                    end else begin
                        init_counter <= init_counter + 1;
                    end
                end
                
                RESET_DONE: begin
                    // Handle allocation requests
                    if (alloc_req && free_count_reg > 0) begin
                        alloc_addr <= free_list[free_head];
                        free_head <= (free_head + 1) % MAX_ORDERS;
                        free_count_reg <= free_count_reg - 1;
                        alloc_ack <= 1'b1;
                    end
                    
                    // Handle deallocation requests
                    if (dealloc_req && free_count_reg < MAX_ORDERS) begin
                        free_tail <= (free_tail + 1) % MAX_ORDERS;
                        free_list[(free_tail + 1) % MAX_ORDERS] <= dealloc_addr;
                        free_count_reg <= free_count_reg + 1;
                        dealloc_ack <= 1'b1;
                        
                        // Clear the deallocated memory entry
                        order_memory[dealloc_addr] <= '0;
                    end
                end
            endcase
            
            // Pipeline memory requests for better timing
            mem_req_reg <= mem_req;
            mem_req_valid <= mem_req.write_en || mem_req.read_en;
            
            // Handle memory write operations
            if (mem_req_reg.write_en && mem_req_valid) begin
                order_memory[mem_req_reg.addr] <= mem_req_reg.data;
            end
        end
    end
    
    // Memory read operations (combinatorial for low latency)
    always_comb begin
        mem_resp.data = order_memory[mem_req.addr];
        mem_resp.valid = mem_req.read_en;
    end
    
    // Status outputs
    assign memory_full = (free_count_reg == 0) && (reset_state == RESET_DONE);
    assign free_count = free_count_reg;
    assign reset_done = (reset_state == RESET_DONE) && (free_count_reg == MAX_ORDERS[COUNT_WIDTH-1:0]);
    
    // Assertions for debugging
    `ifdef SIMULATION
        // Monitor initialization progress and state
        always_ff @(posedge clk) begin
            if (reset_state == RESET_INIT && (init_counter % 1000 == 0)) begin
                $display("[%0t] Memory Manager: Initializing... %0d/%0d entries done", 
                        $time, init_counter, MAX_ORDERS);
            end
            
            // Debug state and counters every 1000 ns
            if ($time % 1000 == 0 && $time > 0) begin
                $display("[%0t] DEBUG: reset_state=%0d, init_counter=%0d, free_count=%0d, memory_full=%b, reset_done=%b", 
                        $time, reset_state, init_counter, free_count_reg, memory_full, reset_done);
            end
        end
        
        // Report when initialization completes
        logic prev_reset_state_was_init;
        always_ff @(posedge clk) begin
            prev_reset_state_was_init <= (reset_state == RESET_INIT);
            if (reset_state == RESET_DONE && prev_reset_state_was_init) begin
                $display("[%0t] Memory Manager: Initialization COMPLETE - %0d entries available", 
                        $time, free_count_reg);
            end
        end
        
        // Check for double allocation
        always_ff @(posedge clk) begin
            if (alloc_req && memory_full) begin
                $error("Memory allocation requested when memory is full!");
            end
        end
        
        // Check for invalid deallocation
        always_ff @(posedge clk) begin
            if (dealloc_req && dealloc_addr >= MAX_ORDERS) begin
                $error("Invalid deallocation address: %0d", dealloc_addr);
            end
        end
    `endif

endmodule
