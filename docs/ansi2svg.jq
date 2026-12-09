# One ANSI status line (stdin, raw text) to an SVG card on stdout. Run: jq -Rj -f docs/ansi2svg.jq
# Source and output are pure ASCII and all numbers are integers, so every jq prints the same bytes.
# Bars are rects (one cell wide each) and words are pinned with textLength: the grid does not
# depend on which monospace font the viewer has.

def cell: 8;       # width of one terminal column
def padx: 12;
def pady: 10;
def rowh: 18;
def base: {fg: "#c9d1d9", dim: false, bold: false};

def sgr($code; $sty):
    if   $code == "0"        then base
    elif $code == "2"        then $sty + {dim: true}
    elif $code == "1;93"     then $sty + {fg: "#e3b341", bold: true}
    elif $code == "35"       then $sty + {fg: "#c678dd"}
    elif $code == "31"       then $sty + {fg: "#f85149"}
    elif $code == "38;5;194" then $sty + {fg: "#d7ffd7"}
    elif $code == "38;5;208" then $sty + {fg: "#ff8700"}
    else error("unknown SGR code " + $code)   # a new color in statusline.sh must be mapped here
    end;

# Columns taken by one character: emoji and the hourglass/stopwatch signs are 2 wide.
def columns: if . >= 126976 or . == 9203 or . == 9201 then 2 else 1 end;

# Bar blocks: opacity by codepoint (full, dark shade, light shade)
def bar_opacity: if . == 9608 then "1" elif . == 9619 then ".75" elif . == 9617 then ".25" else null end;

def escape: if . == 38 then "&amp;" elif . == 60 then "&lt;" elif . == 62 then "&gt;" else ([.] | implode) end;

def paint($sty):
    " fill=\"\($sty.fg)\""
    + (if $sty.dim  then " fill-opacity=\".6\""      else "" end)
    + (if $sty.bold then " font-weight=\"bold\"" else "" end);

def cells:
    reduce .[] as $c ({state: 0, params: "", sty: base, cells: []};
        if .state == 1 then
            if $c == 91 then .state = 2 | .params = "" else error("bad escape sequence") end
        elif .state == 2 then
            if $c == 109 then .state = 0 | .sty = sgr(.params; .sty)
            else .params += ([$c] | implode) end
        elif $c == 27 then .state = 1
        else .cells += [{c: $c, w: ($c | columns), sty: .sty}]
        end)
    | .cells;

def flush:
    if .word == null then .
    else .out += "<text x=\"\(padx + .word.col * cell)\" y=\"\(pady + 14)\" textLength=\"\(.word.n * cell)\" lengthAdjust=\"spacingAndGlyphs\"\(paint(.word.sty))>\(.word.text)</text>\n"
        | .word = null
    end;

def layout:
    reduce .[] as $k ({col: 0, out: "", word: null};
        if $k.c == 32 then flush | .col += 1
        elif ($k.c | bar_opacity) != null then
            flush
            | .out += "<rect class=\"b\" x=\"\(padx + .col * cell)\" y=\"\(pady + 2)\" width=\"\(cell)\" height=\"14\" fill=\"\($k.sty.fg)\" fill-opacity=\"\($k.c | bar_opacity)\"/>\n"
            | .col += 1
        elif $k.c < 128 then
            (if .word != null and .word.sty == $k.sty then .
             else flush | .word = {col: .col, text: "", n: 0, sty: $k.sty} end)
            | .word.text += ($k.c | escape) | .word.n += 1 | .col += 1
        else
            flush
            | .out += "<text x=\"\(padx + .col * cell + $k.w * cell / 2)\" y=\"\(pady + 14)\" text-anchor=\"middle\"\(paint($k.sty))>&#\($k.c);</text>\n"
            | .col += $k.w
        end)
    | flush;

explode | cells | layout
| (2 * padx + .col * cell) as $w
| (2 * pady + rowh) as $h
| "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\($w)\" height=\"\($h)\" viewBox=\"0 0 \($w) \($h)\" font-family=\"ui-monospace,SFMono-Regular,Menlo,Consolas,'Liberation Mono',monospace\" font-size=\"13\">\n"
  + "<rect width=\"\($w)\" height=\"\($h)\" rx=\"6\" fill=\"#0d1117\"/>\n"
  + .out
  + "</svg>\n"
