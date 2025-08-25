/**
 * Order Book Package
 * Contains all type definitions, parameters, and interfaces for the hardware order book
 */
package order_book_pkg;

    // System parameters
    parameter int MAX_ORDERS = 1024;  // Maximum number of concurrent orders
    parameter int ADDR_WIDTH = $clog2(MAX_ORDERS);  // 14 bits for 16K orders
    // Counter widths for quantities that can equal capacity (need +1 range)
    parameter int COUNT_WIDTH = $clog2(MAX_ORDERS + 1);
    parameter int LUT_COUNT_WIDTH = $clog2((2*MAX_ORDERS) + 1);
    parameter int PRICE_WIDTH = 32;
    parameter int QTY_WIDTH = 32;
    parameter int ORDER_ID_WIDTH = 64;
    
    // Operation codes
    typedef enum logic [1:0] {
        OP_INVALID = 2'b00,
        OP_ADD     = 2'b01,
        OP_CANCEL  = 2'b10,
        OP_MODIFY  = 2'b11
    } op_code_t;
    
    // Order side
    typedef enum logic {
        SIDE_BID = 1'b0,  // Buy orders
        SIDE_ASK = 1'b1   // Sell orders
    } side_t;
    
    // Order structure stored in BRAM
    typedef struct packed {
        logic [ORDER_ID_WIDTH-1:0] order_id;
        logic [PRICE_WIDTH-1:0]    price;
        logic [QTY_WIDTH-1:0]      quantity;
        logic [ADDR_WIDTH-1:0]     next_ptr;     // Next order in sorted list
        logic [ADDR_WIDTH-1:0]     prev_ptr;     // Previous order (for doubly-linked list)
        logic                      valid;        // Order is valid/active
    } order_node_t;
    
    // Input message structure
    typedef struct packed {
        op_code_t                  op_code;
        logic [ORDER_ID_WIDTH-1:0] order_id;
        logic [PRICE_WIDTH-1:0]    price;
        logic [QTY_WIDTH-1:0]      quantity;
        side_t                     side;
        logic                      valid;
    } order_msg_t;
    
    // BBO (Best Bid/Offer) output structure
    typedef struct packed {
        logic [PRICE_WIDTH-1:0] price;
        logic [QTY_WIDTH-1:0]   quantity;
        logic                   valid;
    } bbo_t;
    
    // Lookup table entry for Order ID -> Address mapping
    typedef struct packed {
        logic [ORDER_ID_WIDTH-1:0] order_id;
        logic [ADDR_WIDTH-1:0]     address;
        logic                      valid;
    } lut_entry_t;
    
    // Memory interface for order operations
    typedef struct packed {
        logic [ADDR_WIDTH-1:0]  addr;
        order_node_t            data;
        logic                   write_en;
        logic                   read_en;
    } mem_req_t;
    
    typedef struct packed {
        order_node_t data;
        logic        valid;
    } mem_resp_t;
    
    // Constants
    parameter logic [ADDR_WIDTH-1:0] NULL_PTR = '0;
    parameter logic [ADDR_WIDTH-1:0] INVALID_ADDR = '1;
    
endpackage
