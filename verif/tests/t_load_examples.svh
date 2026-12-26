// t_load_examples.svh - every assembled example loads and reads back word for
// word. Covers the load path with real programs, and the assembler's output.

class t_load_examples extends pe_base_test;
    string examples[$] = '{
        "uart_tx", "uart_rx", "spi_mode0", "spi_mode3", "i2c", "jtag",
        "can_tx", "can_rx", "can_rx_lc",
        "demo_uart_can", "demo_uart_spi_i2c", "demo_i2c_spi_jtag",
        "demo_uart_spi_i2c_jtag", "demo_uart_spi_jtag_can"};

    function new(pe_env env);
        super.new(env, "t_load_examples");
        timeout_us = 10_000;                 // about 5.7 ms of SPI traffic
    endfunction

    task body();
        foreach (examples[i])
            env.host.load_image(env.image(examples[i]));
    endtask
endclass
