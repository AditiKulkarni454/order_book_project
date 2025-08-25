/**
 * Message Decoder Module
 * Receives parsed order messages and routes them to appropriate bid/ask engines
 * Implements AXI-Stream-like interface for input messages
 */
module message_decoder
    import order_book_pkg::*;
(
    input  logic clk,
    input  logic rst_n,
    
    // Input stream interface (AXI-Stream-like)
    input  order_msg_t  s_axis_msg,
    input  logic        s_axis_valid,
    output logic        s_axis_ready,
    
    // Output to bid engine
    output order_msg_t  bid_msg,
    output logic        bid_msg_valid,
    input  logic        bid_msg_ready,
    
    // Output to ask engine  
    output order_msg_t  ask_msg,
    output logic        ask_msg_valid,
    input  logic        ask_msg_ready,
    
    // Statistics and status
    output logic [31:0] msg_count,
    output logic [31:0] invalid_msg_count,
    output logic        decoder_busy
);

    // Internal registers
    order_msg_t msg_reg;
    logic       msg_valid_reg;
    logic [31:0] msg_counter;
    logic [31:0] invalid_counter;
    
    // State machine for message processing
    typedef enum logic [2:0] {
        IDLE,
        ROUTING,
        WAIT_READY,
        OPERATION_DONE
    } decoder_state_t;
    
    decoder_state_t state;
    
    // Message validation
    function automatic logic is_valid_message(input order_msg_t msg);
        return (msg.valid && 
                msg.op_code != OP_INVALID && 
                msg.order_id != '0 &&
                (msg.op_code == OP_CANCEL || msg.price != '0) &&
                (msg.op_code == OP_CANCEL || msg.quantity != '0));
    endfunction
    
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            msg_reg <= '0;
            msg_valid_reg <= 1'b0;
            msg_counter <= '0;
            invalid_counter <= '0;
            state <= IDLE;
            
            // Reset outputs
            bid_msg <= '0;
            bid_msg_valid <= 1'b0;
            ask_msg <= '0;
            ask_msg_valid <= 1'b0;
            s_axis_ready <= 1'b1;
        end else begin
            case (state)
                IDLE: begin
                    s_axis_ready <= 1'b1;
                    bid_msg_valid <= 1'b0;
                    ask_msg_valid <= 1'b0;
                    
                    if (s_axis_valid && s_axis_ready) begin
                        msg_reg <= s_axis_msg;
                        msg_valid_reg <= 1'b1;
                        msg_counter <= msg_counter + 1;
                        
                        if (is_valid_message(s_axis_msg)) begin
                            state <= ROUTING;
                            s_axis_ready <= 1'b0;
                        end else begin
                            invalid_counter <= invalid_counter + 1;
                            // Stay in IDLE for invalid messages
                        end
                    end
                end
                
                ROUTING: begin
                    if (msg_reg.side == SIDE_BID) begin
                        bid_msg <= msg_reg;
                        bid_msg_valid <= 1'b1;
                        ask_msg_valid <= 1'b0;
                        
                        if (bid_msg_ready) begin
                            state <= OPERATION_DONE;
                        end else begin
                            state <= WAIT_READY;
                        end
                    end else begin // SIDE_ASK
                        ask_msg <= msg_reg;
                        ask_msg_valid <= 1'b1;
                        bid_msg_valid <= 1'b0;
                        
                        if (ask_msg_ready) begin
                            state <= OPERATION_DONE;
                        end else begin
                            state <= WAIT_READY;
                        end
                    end
                end
                
                WAIT_READY: begin
                    if ((msg_reg.side == SIDE_BID && bid_msg_ready) ||
                        (msg_reg.side == SIDE_ASK && ask_msg_ready)) begin
                        state <= OPERATION_DONE;
                    end
                end
                
                OPERATION_DONE: begin
                    bid_msg_valid <= 1'b0;
                    ask_msg_valid <= 1'b0;
                    msg_valid_reg <= 1'b0;
                    state <= IDLE;
                end
            endcase
        end
    end
    
    // Continuous assignments
    assign msg_count = msg_counter;
    assign invalid_msg_count = invalid_counter;
    assign decoder_busy = (state != IDLE);
    
    // Assertions for debugging
    `ifdef SIMULATION
        // Check for protocol violations
        always_ff @(posedge clk) begin
            if (s_axis_valid && !s_axis_ready && state == IDLE) begin
                $error("Input valid asserted when not ready in IDLE state");
            end
        end
        
        // Check for message corruption
        always_ff @(posedge clk) begin
            if (state == ROUTING && !is_valid_message(msg_reg)) begin
                $error("Invalid message in ROUTING state: %p", msg_reg);
            end
        end
        
        // Monitor message statistics
        always_ff @(posedge clk) begin
            if (msg_counter > 0 && (msg_counter % 10000 == 0)) begin
                $info("Processed %0d messages, %0d invalid", msg_counter, invalid_counter);
            end
        end
    `endif

endmodule
