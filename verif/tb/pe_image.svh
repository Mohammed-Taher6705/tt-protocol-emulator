// pe_image.svh - assembler output: memory image + program metadata
//
// Reads what tools/pasm writes for each example:
//   prog.hex   one 17-bit word per line, 5 hex digits
//   prog.json  words_used, and per program: name, origin, length, start,
//              wrap_bottom, wrap_top, side_set, labels
// The JSON is read line by line: pasm writes one key per line.

// One program inside an image.
class pe_prog_info;
    string name;
    int    origin, length, start, wrap_bottom, wrap_top, side_set;
    int    labels[string];                      // label -> absolute word address

    // Address of a label (pe_error if the program has no such label)
    function int label(string n);
        if (!labels.exists(n)) begin
            pe_error($sformatf("program %s has no label '%s'", name, n));
            return 0;
        end
        return labels[n];
    endfunction

    function string convert2string();
        return $sformatf("%s @%0d len=%0d start=%0d wrap=%0d..%0d side_set=%0d",
                         name, origin, length, start, wrap_bottom, wrap_top, side_set);
    endfunction
endclass

// A whole 64-word program memory image.
class pe_image;
    string        name;
    bit [16:0]    words[64];
    int           words_used = -1;
    pe_prog_info  programs[$];

    // Load <dir>/<name>/prog.hex and prog.json. Returns null if either fails.
    static function pe_image from_pasm(string dir, string name);
        pe_image img = new();
        img.name = name;
        if (!img.read_hex({dir, "/", name, "/prog.hex"}))   return null;
        if (!img.read_json({dir, "/", name, "/prog.json"})) return null;
        return img;
    endfunction

    // The program with this name, or null.
    function pe_prog_info find(string prog_name);
        foreach (programs[i])
            if (programs[i].name == prog_name) return programs[i];
        pe_error($sformatf("image %s has no program '%s'", name, prog_name));
        return null;
    endfunction

    function string convert2string();
        string s = $sformatf("image %s: %0d words", name, words_used);
        foreach (programs[i]) s = {s, "\n    ", programs[i].convert2string()};
        return s;
    endfunction

    // ------------------------------------------------------------ prog.hex
    function bit read_hex(string path);
        int        fd, n = 0;
        string     line;
        bit [31:0] w;
        fd = $fopen(path, "r");
        if (fd == 0) begin
            pe_error($sformatf("cannot open %s", path));
            return 0;
        end
        while ($fgets(line, fd)) begin
            if ($sscanf(line, "%h", w) != 1) continue;          // blank line
            if (n == 64) begin
                pe_error($sformatf("%s: more than 64 words", path));
                break;
            end
            if (w > 32'h1FFFF)
                pe_error($sformatf("%s line %0d: %h is wider than 17 bits", path, n + 1, w));
            words[n++] = w[16:0];
        end
        $fclose(fd);
        return 1;
    endfunction

    // ------------------------------------------------------------ prog.json
    function bit read_json(string path);
        int          fd, v;
        string       line;
        bit          in_labels = 0;
        pe_prog_info p;
        fd = $fopen(path, "r");
        if (fd == 0) begin
            pe_error($sformatf("cannot open %s", path));
            return 0;
        end
        while ($fgets(line, fd)) begin
            // labels block: "name": address, one per line (a label may be called "start")
            if (in_labels) begin
                if (contains(line, "}")) in_labels = 0;
                else if (p != null) add_label(p, line);
                continue;
            end
            if (contains(line, "\"labels\"")) begin
                in_labels = !contains(line, "}");               // "labels": {} closes at once
                continue;
            end
            if (contains(line, "\"name\"")) begin               // a new program starts
                p = new();
                p.name = quoted_value(line);
                programs.push_back(p);
            end
            else if ($sscanf(line, " \"words_used\": %d", v) == 1) words_used = v;
            else if (p == null) continue;                       // top-level keys before the programs
            else if ($sscanf(line, " \"origin\": %d",      v) == 1) p.origin      = v;
            else if ($sscanf(line, " \"length\": %d",      v) == 1) p.length      = v;
            else if ($sscanf(line, " \"start\": %d",       v) == 1) p.start       = v;
            else if ($sscanf(line, " \"wrap_bottom\": %d", v) == 1) p.wrap_bottom = v;
            else if ($sscanf(line, " \"wrap_top\": %d",    v) == 1) p.wrap_top    = v;
            else if ($sscanf(line, " \"side_set\": %d",    v) == 1) p.side_set    = v;
        end
        $fclose(fd);
        if (words_used < 0 || words_used > 64 || programs.size() == 0) begin
            pe_error($sformatf("%s: missing words_used or programs", path));
            return 0;
        end
        return 1;
    endfunction

    // '        "wbit": 9,'  ->  p.labels["wbit"] = 9
    static function void add_label(pe_prog_info p, string line);
        int q[$];
        int v;
        for (int i = 0; i < line.len(); i++)
            if (line[i] == "\"") q.push_back(i);
        if (q.size() < 2 || q[1] <= q[0] + 1) return;
        if ($sscanf(line.substr(q[1] + 1, line.len() - 1), " : %d", v) == 1)
            p.labels[line.substr(q[0] + 1, q[1] - 1)] = v;
    endfunction

    // ------------------------------------------------------------ string helpers
    static function bit contains(string s, string sub);
        for (int i = 0; i + sub.len() <= s.len(); i++)
            if (s.substr(i, i + sub.len() - 1) == sub) return 1;
        return 0;
    endfunction

    // "name": "uart_tx",  ->  uart_tx   (text between the 3rd and 4th quote)
    static function string quoted_value(string line);
        int q[$];
        for (int i = 0; i < line.len(); i++)
            if (line[i] == "\"") q.push_back(i);
        return (q.size() >= 4) ? line.substr(q[2] + 1, q[3] - 1) : "";
    endfunction
endclass
