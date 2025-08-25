/**
 * Order ID Lookup Table (LUT)
 * Maps Order ID to BRAM address for fast order cancellation and modification
 * Uses a hash table with linear probing for collision resolution
 */
module order_id_lut
    import order_book_pkg::*;
(
    input  logic clk,
    input  logic rst_n,
    
    // Lookup interface
    input  logic [ORDER_ID_WIDTH-1:0] lookup_order_id,
    input  logic                      lookup_req,
    output logic [ADDR_WIDTH-1:0]     lookup_addr,
    output logic                      lookup_found,
    output logic                      lookup_ack,
    
    // Insert interface
    input  logic [ORDER_ID_WIDTH-1:0] insert_order_id,
    input  logic [ADDR_WIDTH-1:0]     insert_addr,
    input  logic                      insert_req,
    output logic                      insert_ack,
    output logic                      insert_full,
    
    // Delete interface
    input  logic [ORDER_ID_WIDTH-1:0] delete_order_id,
    input  logic                      delete_req,
    output logic                      delete_ack,
    output logic                      delete_found,
    
    // Status
    output logic [LUT_COUNT_WIDTH-1:0]     entries_count,
    output logic                      reset_done
);

    // Hash table parameters
    localparam int HASH_TABLE_SIZE = MAX_ORDERS * 2;  // 2x size to reduce collisions
    localparam int HASH_ADDR_WIDTH = $clog2(HASH_TABLE_SIZE);
    localparam int MAX_PROBE_DISTANCE = 8;  // Maximum linear probe distance
    
    // Hash table storage
    typedef struct packed {
        logic [ORDER_ID_WIDTH-1:0] order_id;
        logic [ADDR_WIDTH-1:0]     address;
        logic                      valid;
    } hash_entry_t;
    
    hash_entry_t hash_table [HASH_TABLE_SIZE-1:0];
    logic [LUT_COUNT_WIDTH-1:0] entry_count;
    
        // State machine for operations
    typedef enum logic [2:0] {
        RESET_INIT,
        IDLE,
        LOOKUP_SEARCH,
        INSERT_SEARCH,
        DELETE_SEARCH,
        OPERATION_DONE
    } lut_state_t;

    lut_state_t state;
    logic [HASH_ADDR_WIDTH-1:0] current_hash;
    logic [3:0] probe_count;
    logic [ORDER_ID_WIDTH-1:0] operation_order_id;
    logic [ADDR_WIDTH-1:0] operation_addr;
    logic [HASH_ADDR_WIDTH-1:0] init_counter;
    
    // Simple hash function (can be improved for better distribution)
    function automatic logic [HASH_ADDR_WIDTH-1:0] hash_function(
        input logic [ORDER_ID_WIDTH-1:0] order_id
    );
        // XOR folding hash - fold the 64-bit order_id into hash_addr_width bits
        logic [HASH_ADDR_WIDTH-1:0] hash;
        hash = order_id[HASH_ADDR_WIDTH-1:0];
        for (int i = HASH_ADDR_WIDTH; i < ORDER_ID_WIDTH; i += HASH_ADDR_WIDTH) begin
            hash ^= order_id[i +: HASH_ADDR_WIDTH];
        end
        return hash % HASH_TABLE_SIZE;
    endfunction
    
    // Initialize hash table
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            entry_count <= '0;
            state <= RESET_INIT;
            current_hash <= '0;
            probe_count <= '0;
            operation_order_id <= '0;
            operation_addr <= '0;
            init_counter <= '0;
            
            // Reset outputs
            lookup_addr <= '0;
            lookup_found <= 1'b0;
            lookup_ack <= 1'b0;
            insert_ack <= 1'b0;
            insert_full <= 1'b0;
            delete_ack <= 1'b0;
            delete_found <= 1'b0;
        end else begin
            // Default output values
            lookup_ack <= 1'b0;
            insert_ack <= 1'b0;
            delete_ack <= 1'b0;
            insert_full <= 1'b0;  // Clear insert_full by default
            
            case (state)
                RESET_INIT: begin
                    // Initialize one entry per clock cycle
                    hash_table[init_counter] <= '0;
                    
                    if (init_counter == HASH_TABLE_SIZE - 1) begin
                        state <= IDLE;
                    end else begin
                        init_counter <= init_counter + 1;
                    end
                end
                
                IDLE: begin
                    if (lookup_req) begin
                        operation_order_id <= lookup_order_id;
                        current_hash <= hash_function(lookup_order_id);
                        probe_count <= 0;
                        state <= LOOKUP_SEARCH;
                        lookup_found <= 1'b0;
                    end else if (insert_req) begin
                        if (entry_count >= HASH_TABLE_SIZE - MAX_PROBE_DISTANCE) begin
                            insert_full <= 1'b1;
                            insert_ack <= 1'b1;
                        end else begin
                            operation_order_id <= insert_order_id;
                            operation_addr <= insert_addr;
                            current_hash <= hash_function(insert_order_id);
                            probe_count <= 0;
                            state <= INSERT_SEARCH;
                            insert_full <= 1'b0;
                        end
                    end else if (delete_req) begin
                        operation_order_id <= delete_order_id;
                        current_hash <= hash_function(delete_order_id);
                        probe_count <= 0;
                        state <= DELETE_SEARCH;
                        delete_found <= 1'b0;
                    end
                end
                
                LOOKUP_SEARCH: begin
                    if (hash_table[current_hash].valid && 
                        hash_table[current_hash].order_id == operation_order_id) begin
                        // Found the entry
                        lookup_addr <= hash_table[current_hash].address;
                        lookup_found <= 1'b1;
                        state <= OPERATION_DONE;
                    end else if (!hash_table[current_hash].valid || 
                               probe_count >= MAX_PROBE_DISTANCE) begin
                        // Entry not found
                        lookup_found <= 1'b0;
                        state <= OPERATION_DONE;
                    end else begin
                        // Continue probing
                        current_hash <= (current_hash + 1) % HASH_TABLE_SIZE;
                        probe_count <= probe_count + 1;
                    end
                end
                
                INSERT_SEARCH: begin
                    if (!hash_table[current_hash].valid) begin
                        // Found empty slot, insert here
                        hash_table[current_hash].order_id <= operation_order_id;
                        hash_table[current_hash].address <= operation_addr;
                        hash_table[current_hash].valid <= 1'b1;
                        entry_count <= entry_count + 1;
                        state <= OPERATION_DONE;
                    end else if (probe_count >= MAX_PROBE_DISTANCE) begin
                        // Could not find slot within probe distance
                        insert_full <= 1'b1;
                        state <= OPERATION_DONE;
                    end else begin
                        // Continue probing
                        current_hash <= (current_hash + 1) % HASH_TABLE_SIZE;
                        probe_count <= probe_count + 1;
                    end
                end
                
                DELETE_SEARCH: begin
                    if (hash_table[current_hash].valid && 
                        hash_table[current_hash].order_id == operation_order_id) begin
                        // Found the entry, delete it
                        hash_table[current_hash] <= '0;
                        entry_count <= entry_count - 1;
                        delete_found <= 1'b1;
                        state <= OPERATION_DONE;
                    end else if (!hash_table[current_hash].valid || 
                               probe_count >= MAX_PROBE_DISTANCE) begin
                        // Entry not found
                        delete_found <= 1'b0;
                        state <= OPERATION_DONE;
                    end else begin
                        // Continue probing
                        current_hash <= (current_hash + 1) % HASH_TABLE_SIZE;
                        probe_count <= probe_count + 1;
                    end
                end
                
                OPERATION_DONE: begin
                    lookup_ack <= 1'b1;
                    insert_ack <= 1'b1;
                    delete_ack <= 1'b1;
                    state <= IDLE;
                end
            endcase
        end
    end
    
    // Status outputs
    assign entries_count = entry_count;
    assign reset_done = (state != RESET_INIT);
    
    // Assertions for debugging
    `ifdef SIMULATION
        always_ff @(posedge clk) begin
            if (insert_req && entry_count >= HASH_TABLE_SIZE) begin
                $error("Hash table overflow!");
            end
        end
        
        always_ff @(posedge clk) begin
            if (state != IDLE && lookup_req) begin
                $warning("Lookup request while LUT is busy");
            end
        end
    `endif

endmodule
