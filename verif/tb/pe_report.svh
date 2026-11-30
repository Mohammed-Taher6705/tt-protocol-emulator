// pe_report.svh - error counting shared by every class and test
//
// Every failed check calls pe_error(), so tb_top can print one verdict
// that a regression script can grep for.

int unsigned pe_n_errors = 0;

function automatic void pe_error(string msg);
    pe_n_errors++;
    $error("%s", msg);
endfunction

function automatic void pe_report_verdict(string test_name);
    if (pe_n_errors == 0)
        $display("\n*** TEST PASSED: %s ***\n", test_name);
    else
        $display("\n*** TEST FAILED: %s, %0d error(s) ***\n", test_name, pe_n_errors);
endfunction
