;; ======================================================================
;;  WBTRANS  -  Chinese -> English annotation for AutoCAD drawings
;;  supports plain TEXT / MTEXT and TArch (Tangent) custom objects
;;
;;  COMMANDS (only two)
;;    WBEXP   step 1: pick the text layers -> export <drawing>_WB_JOB.csv
;;    WBIMP   step 2: read the filled CSV back by handle, draw the English,
;;            and save <drawing>_WB_PAIRS.csv (Chinese-English pairs)
;;
;;  The dictionary is a plain two-column CSV (chinese,english). WorkBuddy
;;  fills the wired English column from it; missing terms are translated
;;  there as well.  The pairs table is for review and for WorkBuddy to add
;;  terms to the dictionary on request - it is never merged automatically.
;;
;;  SAFETY
;;    The drawing is NEVER saved. Every write goes into a single UNDO
;;    group, so one U removes all of it.
;; ======================================================================
(vl-load-com)

;; ------------------------- SETTINGS ----------------------------------
;; English height   = Chinese height x WB-HEIGHT-K
;; 0.5 is NOT the same visual weight: a CJK glyph fills its whole em box while
;; latin capitals only reach about 0.7 of it, so 0.5 looks like a third.
;; 0.7 puts the two on an even footing on a printout.
(setq WB-HEIGHT-K 0.7)
;; Max English width = Chinese width x WB-WIDTH-K  (wider -> wrap/shrink)
;; a two character Chinese name with a long English one (doctor office) needs
;; room, otherwise the height is cut back and the English looks tiny
(setq WB-WIDTH-K 2.0)
;; English height floor = Chinese height x WB-MIN-K
(setq WB-MIN-K 0.45)
;; Gap between Chinese bottom and English top = Chinese height x WB-GAP-K
(setq WB-GAP-K 0.25)

(setq WB-LAYER        "WB-EN")       ;; the ONE layer this tool writes English to
;; One output layer only.  Whether a label came from the dictionary or from the
;; AI is recorded in WB_JOB.csv (`source`) and in the run report; it does not
;; belong on the sheet.  Three layers made a finished drawing look like it held
;; three kinds of annotation, and the colour had to be forced back to one to
;; hide that.
(setq WB-OUT-COLOR    3)             ;; 3 = green, unchanged from earlier builds
;; Layer names an earlier build used and this one no longer writes.  They are
;; still wiped and still ignored while scanning: a drawing translated by that
;; build would otherwise keep its cyan and red ghosts underneath the new labels.
(setq WB-OLD-LAYERS   '("WB-EN-AI" "WB-EN-MISS"))
;; everything this tool owns, current layer first - used to erase and to skip
(setq WB-OUT-LAYERS   (cons WB-LAYER WB-OLD-LAYERS))
(setq WB-MISS-TEXT    "No corresponding name")
(setq WB-MISS-MAXLEN  30)            ;; do not mark texts longer than this
(setq WB-STYLE        "Standard")
;; how many texts were written through entmake (the primary route), and the
;; last ActiveX error message (both only used for the run report)
(setq WB-EMK-CNT 0)
(setq WB-CTR-FAIL 0)                  ;; texts that could not be centred
(setq WB-WERR nil)
(setq WB-SCAN-BLOCKS  T)             ;; also scan block definitions
(setq WB-PROBE-N 0)                  ;; diagnostics: how many TArch probes printed
(setq WB-TSC 1.0)                    ;; drawing scale of the text being scanned
(setq WB-AX nil)                     ;; centre x when the text is bottom-centre anchored

;; ------------------------- FILTERING ----------------------------------
;; Only these layers are processed.  Empty list = every layer.
;;   (setq WB-ONLY-LAYERS '("G-ROOM-NAME" "A-ANNO-PUB-TEXT"))
(setq WB-ONLY-LAYERS  nil)
;; T when the remembered filter does not fit the current drawing (see
;; WB-FilterCheck): the filter is then ignored for this run only.
(setq WB-FILTER-OFF   nil)
;; These layers are always skipped.
;;   (setq WB-SKIP-LAYERS '("0" "DEFPOINTS"))
(setq WB-SKIP-LAYERS  nil)
;; Only texts whose position falls inside this box are processed.
;; '(x0 y0 x1 y1) in drawing units, nil = no limit.
;; Use this to keep legend / layer tables out of the run.
(setq WB-BOX          nil)
;; Mixed Chinese/Latin names (e.g. medical acronyms) are exported for review.
;; Only a deliberate source=skip in the job table suppresses translation.

;; ------------------------- STATE -------------------------------------
(setq WB-RECS     nil)
(setq WB-SEEN     nil)
(setq WB-MN nil WB-MX nil)
(setq WB-WRAP-CNT 0 WB-SHRINK-CNT 0)
(setq WB-BILINGUAL-CNT 0)

;; scan health counters
(setq WB-SCAN-ERR 0 WB-FALLBACK-CNT 0)

;; ======================================================================
;;  small helpers
;; ======================================================================
(defun WB-Log (s) (princ (strcat "\n[WBTRANS] " s)))

;; property readout.  TArch custom objects do not answer the same way on every
;; engine, so both ActiveX accessors are tried before giving up.
(defun WB-Prop (obj name / r)
  (setq r (vl-catch-all-apply 'vlax-get-property (list obj name)))
  (if (or (vl-catch-all-error-p r) (null r))
    (progn
      (setq r (vl-catch-all-apply 'vlax-get (list obj name)))
      (if (vl-catch-all-error-p r) (setq r nil))))
  r
)

;; first numeric answer among several candidate property names
(defun WB-PropNum (obj names / r nm)
  (setq r nil)
  (foreach nm names
    (if (null r)
      (progn
        (setq r (WB-Prop obj nm))
        (if (not (numberp r)) (setq r nil)))))
  r
)

;; code point of one character (Unicode aware, ASCII fallback)


(defun WB-Trim (s / a b n)
  (setq s (vl-string-translate "\r\n\t" "   " s))
  (setq n (strlen s) a 1)
  (while (and (<= a n) (= (substr s a 1) " ")) (setq a (1+ a)))
  (setq b n)
  (while (and (>= b a) (= (substr s b 1) " ")) (setq b (1- b)))
  (if (<= a b) (substr s a (- b a -1)) "")
)

;; ----------------------------------------------------------------------
;;  NOTE ON STRINGS
;;  In this AutoLISP environment a string is a sequence of ANSI/GBK BYTES,
;;  not Unicode characters: a 4 character Chinese string has strlen 7 and
;;  (ascii ...) returns a raw byte such as 203. Every routine below therefore works on bytes and
;;  additionally understands Unicode code points, so the plugin also works
;;  on an engine that hands out real characters.
;; ----------------------------------------------------------------------

;; true when the string contains Chinese text
(defun WB-HasCJK (s / i n c c2 hit)
  (setq i 1 n (strlen s) hit nil)
  (while (and (<= i n) (not hit))
    (setq c (ascii (substr s i 1)))
    (cond
      ;; Unicode engine: one character is one code point
      ((and (>= c 19968) (<= c 40959)) (setq hit T))
      ((and (>= c 65280) (<= c 65375)) (setq hit T))
      ;; byte engine: a GBK lead byte followed by a valid trail byte.
      ;; the lead must be B0 or above: A1-A9 is the symbol/punctuation block,
      ;; so A1AA (the em dash in a drawing number like DEMO-001)
      ;; used to pass as Chinese and pull pure numbers into the job table
      ((and (>= c 176) (<= c 247) (< i n))
       (setq c2 (ascii (substr s (1+ i) 1)))
       (if (and (>= c2 161) (<= c2 254)) (setq hit T)))
    )
    (setq i (1+ i))
  )
  hit
)

;; normalize a key: drop whitespace, full-width ( ) : , -> half-width,
;; lower case.  Chinese characters are preserved verbatim.


;; drop a leading number / # / - prefix:  "3#stair" -> "stair"


(defun WB-StartsWith (s p / n)
  (setq n (strlen p))
  (and (<= n (strlen s)) (equal (substr s 1 n) p))
)



;; true when the string holds a run of 2 or more ASCII letters
(defun WB-HasLatin (s / i n c run hit)
  (setq i 1 n (strlen s) run 0 hit nil)
  (while (and (<= i n) (not hit))
    (setq c (ascii (substr s i 1)))
    (cond
      ((or (and (>= c 65) (<= c 90)) (and (>= c 97) (<= c 122)))
       (setq run (1+ run)))
      ;; a GBK lead byte swallows the next byte, which is never a letter
      ((and (>= c 161) (<= c 247) (< i n))
       (setq i (1+ i) run 0))
      (T (setq run 0))
    )
    (if (>= run 2) (setq hit T))
    (setq i (1+ i))
  )
  hit
)

;; true when the string is a plain number such as 217 or 110.5


;; true when one character is an ASCII digit


;; drop a trailing number: "room6" -> ("room" . "6")
;; byte wise on purpose: a GBK trail byte is never 48..57, so stopping on the
;; last non digit byte always leaves a whole character in the base part.


;; layer filter, see WB-ONLY-LAYERS / WB-SKIP-LAYERS
;; WB-FILTER-OFF is set by WB-FilterCheck when the remembered filter names
;; layers that do not exist in the current drawing: it is kept in the
;; environment for the drawing it was made for, and ignored here.
(defun WB-LayerOK (lay / ok r)
  (setq ok T)
  (if (and WB-ONLY-LAYERS (not WB-FILTER-OFF))
    (progn
      (setq ok nil)
      (foreach r WB-ONLY-LAYERS (if (equal lay r) (setq ok T)))))
  (if (and ok WB-SKIP-LAYERS)
    (foreach r WB-SKIP-LAYERS (if (equal lay r) (setq ok nil))))
  ok
)

;; a remembered filter belongs to the drawing it was created in.  When none of
;; its layers exist here, silence it for this run instead of silently finding
;; nothing, and say so.


(defun WB-InList (s lst / r hit)
  (setq hit nil)
  (foreach r lst (if (equal s r) (setq hit T)))
  hit
)

;; position filter, see WB-BOX
(defun WB-BoxOK (cx cy / b)
  (setq b WB-BOX)
  (if (null b)
    T
    (and (>= cx (nth 0 b)) (<= cx (nth 2 b))
         (>= cy (nth 1 b)) (<= cy (nth 3 b))))
)

;; split on a single separator character
(defun WB-Split (s sep / res cur i n)
  (setq res '() cur "" i 1 n (strlen s))
  (while (<= i n)
    (if (= (substr s i 1) sep)
      (progn (setq res (cons cur res) cur ""))
      (setq cur (strcat cur (substr s i 1))))
    (setq i (1+ i))
  )
  (reverse (cons cur res))
)

;; the layer filter is remembered between sessions in the environment
(defun WB-LoadLayerFilter (/ s d)
  (setq s (getenv "WB_ONLY_LAYERS")
        d (getenv "WB_ONLY_DWG"))
  (if (and s (/= s ""))
    (setq WB-ONLY-LAYERS (WB-Split s "|"))
    (setq WB-ONLY-LAYERS nil))
  ;; a layer list belongs to the drawing it was picked in: layer names are
  ;; shared between disciplines but a handle is not, so carrying the list
  ;; across drawings silently widens the export.  A drawing change starts clean.
  (if (and d (/= d "") (/= d (getvar "DWGNAME")))
    (progn
      (setq WB-ONLY-LAYERS nil)
      (WB-SaveLayerFilter)
      (WB-Log (strcat "layer list reset - it belonged to " d))))
)

(defun WB-SaveLayerFilter (/ s r)
  (setq s "")
  (foreach r WB-ONLY-LAYERS
    (setq s (strcat s (if (= s "") "" "|") r)))
  (setenv "WB_ONLY_LAYERS" s)
  (setenv "WB_ONLY_DWG" (getvar "DWGNAME"))
)

;; CSV line -> list of fields (double quotes handled)
(defun WB-ParseCSV (line / res cur i n ch inq)
  (setq res '() cur "" i 1 n (strlen line) inq nil)
  (while (<= i n)
    (setq ch (substr line i 1))
    (cond
      ((= ch "\"")
       (if inq
         (if (and (< i n) (= (substr line (1+ i) 1) "\""))
           (progn (setq cur (strcat cur "\"")) (setq i (1+ i)))
           (setq inq nil))
         (setq inq T)))
      ((and (= ch ",") (not inq)) (setq res (cons cur res) cur ""))
      (T (setq cur (strcat cur ch)))
    )
    (setq i (1+ i))
  )
  (if inq nil (reverse (cons cur res)))
)

(defun WB-SplitWords (s / res cur i n ch)
  (setq res '() cur "" i 1 n (strlen s))
  (while (<= i n)
    (setq ch (substr s i 1))
    (if (= ch " ")
      (progn
        (if (/= cur "") (setq res (cons cur res)))
        (setq cur ""))
      (setq cur (strcat cur ch)))
    (setq i (1+ i))
  )
  (if (/= cur "") (setq res (cons cur res)))
  (reverse res)
)

;; AutoLISP has no SUBLIST: start is 0-based, len clamps
(defun WB-Sub (lst start len / r i x)
  (setq r '() i 0)
  (foreach x lst
    (if (and (>= i start) (< i (+ start len))) (setq r (cons x r)))
    (setq i (1+ i))
  )
  (reverse r)
)

(defun WB-Join (lst / r)
  (setq r "")
  (foreach w lst (setq r (strcat r (if (= r "") "" " ") w)))
  r
)

;; split into two lines at the word boundary nearest the middle
(defun WB-TwoLines (s / ws n i best bestdiff l r diff)
  (setq ws (WB-SplitWords s) n (length ws))
  (if (< n 2)
    (list s)
    (progn
      (setq best 1 bestdiff 99999 i 1)
      (while (< i n)
        (setq l (WB-Join (WB-Sub ws 0 i))
              r (WB-Join (WB-Sub ws i n))
              diff (abs (- (strlen l) (strlen r))))
        (if (< diff bestdiff) (setq bestdiff diff best i))
        (setq i (1+ i))
      )
      (list (WB-Join (WB-Sub ws 0 best))
            (WB-Join (WB-Sub ws best n)))
    )
  )
)

;; rough width of a string at height h, used when textbox cannot measure it
;; CJK counts as one full square, ASCII as 0.48 of it.  measuring real
;; annotations gives about 0.40 em per mixed case character, so 0.55
;; over-estimated by a third and made good text shrink for no reason.
(defun WB-EstWidth (s h / i n c w)
  (setq i 1 n (strlen s) w 0.0)
  (while (<= i n)
    (setq c (ascii (substr s i 1)))
    (cond
      ((and (>= c 161) (<= c 247) (< i n))
       (setq w (+ w h) i (1+ i)))
      ((= c 32) (setq w (+ w (* h 0.28))))
      (T (setq w (+ w (* h 0.48))))
    )
    (setq i (1+ i))
  )
  w
)

;; measured width of a text at height h.
;; textbox needs a REAL entity: a hand built list only works on some engines,
;; so an estimate is used when it answers nil.
(defun WB-TBox (en h / tb)
  (setq tb (vl-catch-all-apply 'textbox
             (list (list '(0 . "TEXT")
                         (cons 1 en)
                         (cons 40 h)
                         (cons 7 WB-STYLE)
                         (cons 41 1.0)
                         (cons 50 0.0)))))
  (if (or (vl-catch-all-error-p tb) (null tb) (null (cadr tb)))
    (WB-EstWidth en h)
    (abs (- (car (cadr tb)) (car (car tb))))
  )
)

;; ======================================================================
;;  dictionary
;; ======================================================================
;; join a folder and a file name, tolerating a missing trailing slash


;; full path of NAME inside DIR when it exists, otherwise nil






;; the AI table always sits next to the main table under a fixed name, so
;; nobody has to configure a second path.  A missing file is normal.
;; A UTF-16/UTF-8 BOM is refused on purpose: silently reading it as GBK would
;; turn every Chinese key into garbage and look like "the AI table is ignored".


;; ======================================================================
;;  scanning
;; ======================================================================
;; ======================================================================
;;  geometry
;;  GetBoundingBox cannot be read from AutoLISP in this environment: its
;;  output parameters come back nil no matter how they are passed, so the
;;  box is rebuilt from the DXF data instead.
;; ======================================================================
(defun WB-Rot (px py lx ly c s)
  (list (+ px (- (* lx c) (* ly s)))
        (+ py (+ (* lx s) (* ly c))))
)

(defun WB-BoxFromCorners (pts / x0 y0 x1 y1 p x y)  (setq x0 nil y0 nil x1 nil y1 nil)
  (foreach p pts
    (setq x (nth 0 p) y (nth 1 p))
    (if (or (null x0) (< x x0)) (setq x0 x))
    (if (or (null x1) (> x x1)) (setq x1 x))
    (if (or (null y0) (< y y0)) (setq y0 y))
    (if (or (null y1) (> y y1)) (setq y1 y))
  )
  (if (and x0 x1 y0 y1 (> x1 x0) (> y1 y0))
    (list x0 y0 x1 y1)
    nil)
)

;; grow a box about the corner the text is anchored on.  TArch proxy DXF
;; reports the un-scaled size, so "6 units at 1:100" has to become the 600 the
;; drawing really shows.  Single-line text anchors on the lower-left corner,
;; multi-line text on the upper-left one, so DOWN decides which corner is fixed.
;; move a box sideways so that its middle sits on AX.
;; TCH text is anchored bottom-centre (dxf 72 = 8): group 10 is the middle of
;; the run, not its left edge, so a box built from it must be re-centred after
;; the drawing scale has been applied.
(defun WB-RecentreX (bb ax / w)
  (setq w (/ (- (nth 2 bb) (nth 0 bb)) 2.0))
  (list (- ax w) (nth 1 bb) (+ ax w) (nth 3 bb))
)

(defun WB-ScaleBox (bb k down / x0 y0 y1)
  (setq x0 (nth 0 bb))
  (if down
    (progn
      (setq y1 (nth 3 bb))
      (list x0
            (- y1 (* (- y1 (nth 1 bb)) k))
            (+ x0 (* (- (nth 2 bb) x0) k))
            y1))
    (progn
      (setq y0 (nth 1 bb))
      (list x0
            y0
            (+ x0 (* (- (nth 2 bb) x0) k))
            (+ y0 (* (- (nth 3 bb) y0) k)))))
)

;; plain TEXT: measure with textbox on an unrotated copy, then rotate.
;; The offsets textbox returns are ALWAYS relative to group 10, also for
;; centre / right justified text, where group 11 sits at the anchor point.
;; Substituting group 11 moved the whole box sideways by (11 - 10), so the
;; English text came out shifted - group 10 is the only correct base.
(defun WB-GeomText (ed / ed0 tb p rot c s x0 y0 w h pts)
  (setq ed0 (if (assoc 50 ed)
              (subst (cons 50 0.0) (assoc 50 ed) ed)
              (append ed (list (cons 50 0.0)))))
  (setq tb (vl-catch-all-apply 'textbox (list ed0)))
  (if (or (vl-catch-all-error-p tb) (null tb))
    nil
    (progn
      (setq rot (cdr (assoc 50 ed)))
      (if (null rot) (setq rot 0.0))
      (setq c (cos rot) s (sin rot))
      (setq x0 (car (car tb)) y0 (cadr (car tb))
            w  (- (car (cadr tb)) x0)
            h  (- (cadr (cadr tb)) y0))
      (setq p (cdr (assoc 10 ed)))
      (if (or (null p) (<= w 0.0) (<= h 0.0))
        nil
        (progn
          (setq pts (list (WB-Rot (nth 0 p) (nth 1 p) x0 y0 c s)
                          (WB-Rot (nth 0 p) (nth 1 p) (+ x0 w) y0 c s)
                          (WB-Rot (nth 0 p) (nth 1 p) (+ x0 w) (+ y0 h) c s)
                          (WB-Rot (nth 0 p) (nth 1 p) x0 (+ y0 h) c s)))
          (WB-BoxFromCorners pts)
        )
      )
    )
  )
)

;; MTEXT: group 42 / 43 already hold the measured width and height
(defun WB-GeomMText (ed / p rot c s w h att x0 y0 pts)
  (setq p   (cdr (assoc 10 ed))
        w   (cdr (assoc 42 ed))
        h   (cdr (assoc 43 ed))
        att (cdr (assoc 71 ed))
        rot (cdr (assoc 50 ed)))
  (if (null rot) (setq rot 0.0))
  (if (null att) (setq att 1))
  (setq c (cos rot) s (sin rot))
  (if (or (null p) (null w) (null h) (<= w 0.0) (<= h 0.0))
    nil
    (progn
      ;; horizontal anchor: 1/4/7 left, 2/5/8 centre, 3/6/9 right
      (setq x0 (cond ((member att '(3 6 9)) (- w))
                     ((member att '(2 5 8)) (- (/ w 2.0)))
                     (T 0.0)))
      ;; vertical anchor: 1-3 top, 4-6 middle, 7-9 bottom
      (setq y0 (cond ((<= att 3) (- h))
                     ((<= att 6) (- (/ h 2.0)))
                     (T 0.0)))
      (setq pts (list (WB-Rot (nth 0 p) (nth 1 p) x0 y0 c s)
                      (WB-Rot (nth 0 p) (nth 1 p) (+ x0 w) y0 c s)
                      (WB-Rot (nth 0 p) (nth 1 p) (+ x0 w) (+ y0 h) c s)
                      (WB-Rot (nth 0 p) (nth 1 p) x0 (+ y0 h) c s)))
      (WB-BoxFromCorners pts)
    )
  )
)

;; last resort for a text whose style cannot be measured by textbox: build the
;; box from the DXF list itself.  Group 10 is the insertion point, 40 the
;; height, 1 the string, 50 the rotation; MTEXT also carries 42/43.  The width
;; is estimated only when the group is missing or looks like a paragraph box.
(defun WB-GeomDXF (ed / ty p h txt w we rot c s dy al)
  (setq ty  (cdr (assoc 0 ed))
        h   (cdr (assoc 40 ed))
        txt (cdr (assoc 1 ed))
        w   (cdr (assoc 42 ed))
        rot (cdr (assoc 50 ed))
        al  (cdr (assoc 72 ed)))
  (setq p (cdr (assoc 10 ed)))
  (if (and (null p) (cdr (assoc 11 ed)))
    (setq p (cdr (assoc 11 ed))))
  (if (not (numberp rot)) (setq rot 0.0))
  (if (and (numberp h) (> h 0.0) txt)
    (setq we (WB-EstWidth txt h)))
  (if (or (null w) (not (numberp w)) (<= w 0.0)
          (and we (> w (* 4.0 we))))
    (setq w we))
  (if (and p (vl-consp p) (> (length p) 1)
           (numberp h) (> h 0.0)
           (numberp w) (> w 0.0))
    (progn
      (setq c (cos rot) s (sin rot)
            ;; TEXT is anchored on the baseline, MTEXT near its top
            dy (if (equal ty "MTEXT") (- h) 0.0))
      ;; 72 = 8 is the TCH "bottom middle" anchor: group 10 holds the middle
      ;; of the text, so the caller has to centre the box on it afterwards
      (if (equal al 8) (setq WB-AX (nth 0 p)))
      (WB-BoxFromCorners
        (list (WB-Rot (nth 0 p) (nth 1 p) 0.0 dy c s)
              (WB-Rot (nth 0 p) (nth 1 p) w dy c s)
              (WB-Rot (nth 0 p) (nth 1 p) w (+ dy h) c s)
              (WB-Rot (nth 0 p) (nth 1 p) 0.0 (+ dy h) c s))))
    nil)
)

;; custom objects (TArch) and every text whose DXF geometry cannot be read:
;; estimate the box from properties.  Plain TEXT / MTEXT keep their string in
;; TextString - only TArch objects use Text, so reading just Text silently
;; dropped every ordinary text that reached this path.
(defun WB-GeomCustom (e ty / p h sc txt w hh rot c s dy)
  (setq p  (or (WB-Prop e 'InsertionPoint)
               (WB-Prop e 'Position)
               (WB-Prop e 'TextPosition)
               (WB-Prop e 'InsertPoint)))
  (setq h  (if (= ty "TDbDrawingName")
              (WB-PropNum e '(NameHeight Height TextHeight))
              (WB-PropNum e '(Height TextHeight))))
  (setq sc (WB-PropNum e '(Scale TextScale ScaleFactor)))
  (setq txt (cond
              ((= ty "TDbDrawingName") (or (WB-Prop e 'NameText) (WB-Prop e 'Text)))
              (T (or (WB-Prop e 'Text)
                     (WB-Prop e 'TextString)
                     (WB-Prop e 'Contents)))))
  (setq rot (WB-Prop e 'Rotation))
  (if (not (numberp rot)) (setq rot 0.0))
  (setq c (cos rot) s (sin rot))
  (if (and p h txt)
    (progn
      (if (vlax-variant-p p) (setq p (vlax-variant-value p)))
      (if (= (type p) 'SAFEARRAY)
        (setq p (vl-catch-all-apply 'vlax-safearray->list (list p))))
      (if (and (listp p) (numberp (nth 0 p)) (numberp (nth 1 p)))
        (setq p (list (nth 0 p) (nth 1 p)))
        (setq p nil))
      (if (and p (numberp h) (> h 0.0)) (setq h (* (float h) (if (numberp sc) (float sc) 1.0))))
      (if p (setq w (WB-EstWidth txt h)))
      ;; single-line text (plain or TArch) anchors on the baseline and the box
      ;; grows up; MTEXT and TArch multi-line text anchor near the top
      (if (and p (> h 0.0))
        (setq dy (if (or (= ty "AcDbText") (= ty "TDbText")) 0.0 (- h))))
      (if (or (null p) (null w) (<= w 0.0) (<= h 0.0))
        (progn (setq WB-CF "size") nil)
        (progn
          (setq hh h)
          (WB-BoxFromCorners
            (list (WB-Rot (nth 0 p) (nth 1 p) 0.0 dy c s)
                  (WB-Rot (nth 0 p) (nth 1 p) w dy c s)
                  (WB-Rot (nth 0 p) (nth 1 p) w (+ dy hh) c s)
                  (WB-Rot (nth 0 p) (nth 1 p) 0.0 (+ dy hh) c s)))
        )
      )
    )
    (progn
      (setq WB-CF (cond ((null p) "no-point")
                        ((null h) "no-height")
                        (T "no-text")))
      nil)
  )
)

;; the ActiveX bounding box is the one source every object answers, including
;; TArch drawing names, which expose no Position / InsertionPoint at all and
;; whose proxy DXF therefore reports a point near the origin.
(defun WB-AxPt (x)
  (if (= (type x) 'VARIANT)
    (setq x (vl-catch-all-apply 'vlax-variant-value (list x))))
  (if (vl-catch-all-error-p x) (setq x nil))
  (if (= (type x) 'SAFEARRAY)
    (setq x (vl-catch-all-apply 'vlax-safearray->list (list x))))
  (if (vl-catch-all-error-p x) (setq x nil))
  (if (and (listp x) (numberp (nth 0 x)) (numberp (nth 1 x)))
    (list (float (nth 0 x)) (float (nth 1 x))))
)

;; the ActiveX bounding box is the only source every object answers, including
;; TArch drawing names, which expose no Position / InsertionPoint at all.
;; the out-parameters are filled inside a lambda: the method is allowed to
;; refuse and leave them nil, and that must never throw inside the scan.
(defun WB-AxBox (e / r mn mx a b)
  (setq r (vl-catch-all-apply 'vlax-invoke (list e 'GetBoundingBox)))
  (if (or (vl-catch-all-error-p r) (null r))
    (setq r (vl-catch-all-apply
              '(lambda (obj / p q)
                 (setq p nil q nil)
                 (vla-GetBoundingBox obj 'p 'q)
                 (list p q))
              (list e))))
  (if (and (not (vl-catch-all-error-p r)) (listp r) (nth 1 r))
    (progn
      (setq a (WB-AxPt (nth 0 r))
            b (WB-AxPt (nth 1 r)))
      (if (and a b (> (car b) (car a)) (> (cadr b) (cadr a)))
        (list (car a) (cadr a) (car b) (cadr b)))))
)

;; returns (x0 y0 x1 y1) or nil.  WB-GF records the stage that failed, so a
;; drawing full of unreadable texts can be diagnosed instead of guessed.
(defun WB-Geom (e ty / en ed r)
  (setq WB-GF "ename" r nil WB-AX nil)
  ;; TArch objects: the proxy DXF carries the *unscaled* height, so the
  ;; properties (Height x Scale) are the only truthful source.  Ask them first,
  ;; otherwise a 6mm text annotated at 1:100 comes back as 6 units instead of 600.
  (if (or (= ty "TDbText") (= ty "TDbMText") (= ty "TDbDrawingName"))
    (progn
      (setq WB-GF "tarch-prop")
      ;; a TArch drawing name has no Position / InsertionPoint, so the property
      ;; route can only invent one - measure it through ActiveX instead
      (if (= ty "TDbDrawingName")
        (progn
          (setq r (vl-catch-all-apply 'WB-AxBox (list e)))
          (if (vl-catch-all-error-p r) (setq r nil))))
      (if (null r)
        (progn
          (setq r (vl-catch-all-apply 'WB-GeomCustom (list e ty)))
          (if (vl-catch-all-error-p r) (setq r nil))))))
  (if (null r)
    (progn
      (setq WB-GF "ename")
      (setq en (vl-catch-all-apply 'vlax-vla-object->ename (list e)))
      (if (and (not (vl-catch-all-error-p en)) en)
        (progn
          (setq WB-GF "entget")
          (setq ed (vl-catch-all-apply 'entget (list en)))
          (if (and (not (vl-catch-all-error-p ed)) ed)
            (progn
              (setq r (if (equal (cdr (assoc 0 ed)) "MTEXT")
                        (WB-GeomMText ed)
                        (WB-GeomText ed)))
              (if (null r)
                (progn
                  (setq WB-GF "textbox")
                  ;; the style cannot be measured, but the DXF list still holds
                  ;; the string, the height and the insertion point
                  (setq r (vl-catch-all-apply 'WB-GeomDXF (list ed)))
                  (if (or (vl-catch-all-error-p r) (null r))
                    (progn
                      (setq WB-GF "textbox+dxf")
                      (setq r nil))))))))))
  )
  (if (null r)
    (progn
      (setq r (WB-GeomCustom e ty))
      (if (null r) (setq WB-GF (strcat WB-GF "+custom/" WB-CF)))))
  ;; TArch proxy geometry is un-scaled: grow it about the corner the text is
  ;; anchored on, or a 6mm text annotated at 1:100 stays 6 units instead of 600
  (if (and r (= (substr ty 1 3) "TDb") (/= WB-GF "tarch-prop")
           (numberp WB-TSC) (> WB-TSC 1.0))
    (setq r (WB-ScaleBox r WB-TSC (= ty "TDbMText"))))
  ;; bottom-centre text: the box must straddle group 10, not start on it
  (if (and r (numberp WB-AX))
    (setq r (WB-RecentreX r WB-AX)))
  r
)

;; tally of geometry failure reasons, printed at the end of a scan
(defun WB-CountGF (k / a)
  (setq a (assoc k WB-GF-STAT))
  (if a
    (setq WB-GF-STAT (subst (cons k (1+ (cdr a))) a WB-GF-STAT))
    (setq WB-GF-STAT (cons (cons k 1) WB-GF-STAT)))
)

;; Make sure the output layer exists AND carries the right colour.  The colour
;; half matters: an older build painted WB-EN-AI cyan and WB-EN-MISS red, so on
;; a drawing that was already translated the layer is there with the wrong
;; colour and creating it is a no-op - the new labels would still come out
;; multi-coloured.  Setting the colour on every run is what actually fixes the
;; sheet; it is only reported when it really changes something.
(defun WB-EnsureLayer (doc name color / l)
  (setq l (vl-catch-all-apply 'vla-Item (list (vla-get-Layers doc) name)))
  (if (vl-catch-all-error-p l)
    (progn
      (setq l (vl-catch-all-apply 'vla-Add (list (vla-get-Layers doc) name)))
      (if (not (vl-catch-all-error-p l))
        (vl-catch-all-apply 'vla-put-Color (list l color)))))
  (if (vl-catch-all-error-p l) nil l)
)

(defun WB-ScanOne (e coll owner useFallback / ty txt h sc rot bb lay hd realH rec en ed)
  (setq ty (WB-Prop e 'ObjectName))
  (if (and ty
           (or (= ty "AcDbText") (= ty "AcDbMText")
               (= ty "TDbText")  (= ty "TDbMText")
               (= ty "TDbDrawingName")))
    (progn
      (setq WB-SCAN-TXT (1+ WB-SCAN-TXT))
      (setq txt (cond
                  ((= ty "TDbDrawingName") (WB-Prop e 'NameText))
                  ((or (= ty "TDbText") (= ty "TDbMText")) (WB-Prop e 'Text))
                  (T (WB-Prop e 'TextString))))
      (if txt (setq txt (vl-string-translate "\r\n" "  " txt)))
      ;; a TArch text occasionally answers its own text property with an empty
      ;; string while the string is still in reach - try the alternatives and
      ;; the proxy DXF before writing the object off as "empty"
      (if (or (null txt) (= txt ""))
        (progn
          (setq txt (or (WB-Prop e 'TextString)
                        (WB-Prop e 'Contents)
                        (WB-Prop e 'NameText)))
          (if (or (null txt) (= txt ""))
            (progn
              (setq en (vl-catch-all-apply 'vlax-vla-object->ename (list e)))
              (if (and (not (vl-catch-all-error-p en)) en)
                (progn
                  (setq ed (vl-catch-all-apply 'entget (list en)))
                  (if (and (not (vl-catch-all-error-p ed)) ed)
                    (setq txt (cdr (assoc 1 ed))))))))
          (if txt (setq txt (vl-string-translate "\r\n" "  " txt)))))
      (setq lay (WB-Prop e 'Layer))
      (if lay (setq lay (vl-princ-to-string lay)) (setq lay ""))
      (if (or (null txt) (= txt ""))
        (progn
          (setq WB-RJ-EMPTY (1+ WB-RJ-EMPTY))
          ;; remember layer and handle: a whole layer of unreadable text used to
          ;; vanish from the report without a trace, which is unfixable
          (setq WB-EMPTY (cons (list lay (WB-Prop e 'Handle) ty) WB-EMPTY))))
      (if (WB-InList lay WB-OUT-LAYERS)
        (setq WB-RJ-LAY (1+ WB-RJ-LAY)))
      (if (not (WB-LayerOK lay))
        (setq WB-RJ-LAY (1+ WB-RJ-LAY)))
      (if (and txt (/= txt "")
               (not (WB-InList lay WB-OUT-LAYERS))
               (WB-LayerOK lay))
        (progn
          ;; read the object's own properties first: the box of a TArch text has
          ;; to be built at its *displayed* size, which is Height x Scale
          (setq h   (if (= ty "TDbDrawingName")
                      (WB-PropNum e '(NameHeight Height TextHeight))
                      (WB-PropNum e '(Height TextHeight)))
                sc  (WB-PropNum e '(Scale TextScale ScaleFactor))
                rot (WB-PropNum e '(Rotation))
                hd  (WB-Prop e 'Handle))
          (setq sc  (if (numberp sc) (float sc) 1.0)
                rot (if (numberp rot) (float rot) 0.0))
          (if (equal rot 360.0 1e-6) (setq rot 0.0))
          (setq realH (if (numberp h) (float h) 0.0))
          (if (or (= ty "TDbText") (= ty "TDbMText") (= ty "TDbDrawingName"))
            (setq realH (* realH sc)))
          ;; the proxy DXF of a TArch text holds un-scaled sizes, so the geometry
          ;; stage must know the drawing scale or everything is 100x too small
          (setq WB-TSC (if (and (= (substr ty 1 3) "TDb") (> sc 0.0)) sc 1.0))
          (setq bb (WB-Geom e ty))
          ;; last resort before giving up on a text: the ActiveX box never
          ;; depends on a property name this object may not have
          (if (null bb)
            (progn
              (setq bb (vl-catch-all-apply 'WB-AxBox (list e)))
              (if (vl-catch-all-error-p bb) (setq bb nil))))
          (if (null bb)
            (progn
              (setq WB-FALLBACK-CNT (1+ WB-FALLBACK-CNT))
              (setq WB-RJ-GEOM (1+ WB-RJ-GEOM))
              (WB-CountGF (strcat ty "|" WB-GF))))
          (if (and bb (> (nth 2 bb) (nth 0 bb)) (> (nth 3 bb) (nth 1 bb)))
            (progn
              ;; annotative text reports Height = 0; the real size only lives in
              ;; the annotative scale dictionary, so fall back to the measured box
              (if (<= realH 0.0)
                (progn
                  (setq realH (- (nth 3 bb) (nth 1 bb)))
                  (if (< realH 0.0) (setq realH (- realH)))
                  (setq WB-HGT-FB (1+ WB-HGT-FB))))
              ;; one line of evidence per drawing: what the properties really
              ;; give for a TArch text, so a wrong size can be traced at once
              (if (and (< WB-PROBE-N 3) (= (substr ty 1 3) "TDb"))
                (progn
                  (setq WB-PROBE-N (1+ WB-PROBE-N))
                  (WB-Log (strcat "probe: \"" txt "\"  h="
                                  (if h (rtos h 2 3) "nil")
                                  "  scale=" (if sc (rtos sc 2 3) "nil")
                                  "  boxH=" (rtos (abs (- (nth 3 bb) (nth 1 bb))) 2 3)
                                  "  -> realH=" (rtos realH 2 3))))
              )
              (if (> realH 0.0)
                (progn
                  (setq hd (if hd (vl-princ-to-string hd) ""))
                  (if (WB-BoxOK (/ (+ (nth 0 bb) (nth 2 bb)) 2.0) (nth 1 bb))
                    (progn
                      ;; 6=cx 7=bottom 8=width 9=height 10=rot 11=top, so the
                      ;; English can be hung above the box without re-measuring
                      (setq rec (list hd owner coll ty lay txt
                                      (/ (+ (nth 0 bb) (nth 2 bb)) 2.0)
                                      (nth 1 bb)
                                      (- (nth 2 bb) (nth 0 bb))
                                      realH rot
                                      (nth 3 bb)))
                      (if (or (= hd "") (not (member hd WB-SEEN)))
                        (progn
                          (if (/= hd "") (setq WB-SEEN (cons hd WB-SEEN)))
                          (setq WB-RECS (cons rec WB-RECS))))
                    )
                    (setq WB-RJ-BOX (1+ WB-RJ-BOX))
                  )
                )
                (setq WB-RJ-HGT (1+ WB-RJ-HGT))
              )
            )
            (if bb (setq WB-RJ-SIZE (1+ WB-RJ-SIZE)))
          )
        )
      )
    )
  )
  nil
)

;; one bad object must never abort the whole drawing: every entity is
;; protected, and a failed geometry read is counted instead of thrown
(defun WB-ScanContainer (coll owner / e r)
  (vlax-for e coll
    (setq WB-SCAN-N (1+ WB-SCAN-N))
    (setq r (vl-catch-all-apply 'WB-ScanOne (list e coll owner nil)))
    (if (vl-catch-all-error-p r)
      (progn
        (setq WB-SCAN-ERR (1+ WB-SCAN-ERR))
        (vl-catch-all-apply 'WB-ScanOne (list e coll owner T))))
  )
)

(defun WB-ScanLayouts (doc / lys ln k ly nm blk mid bid)
  (setq lys (vl-catch-all-apply 'vla-get-Layouts (list doc)))
  (if (not (vl-catch-all-error-p lys))
    (progn
      (setq ln (vl-catch-all-apply 'vla-get-Count (list lys)) k 0)
      (setq mid (vl-catch-all-apply 'vla-get-ObjectID
                                    (list (vla-get-ModelSpace doc))))
      (if (numberp ln)
        (while (< k ln)
          (setq ly  (vl-catch-all-apply 'vla-item (list lys k))
                nm  (vl-catch-all-apply 'vla-get-Name (list ly))
                blk (vl-catch-all-apply 'vla-get-Block (list ly)))
          (if (and blk (not (vl-catch-all-error-p blk)))
            (progn
              (setq bid (vl-catch-all-apply 'vla-get-ObjectID (list blk)))
              ;; the model tab's block IS model space.  scanning it a second
              ;; time doubles every text and leaves the dedupe to sort it out,
              ;; which is exactly how a label could look "missing" in a report.
              (if (not (and (not (vl-catch-all-error-p bid))
                            mid
                            (not (vl-catch-all-error-p mid))
                            (equal bid mid)))
                (WB-ScanContainer blk (strcat "Layout:" (vl-princ-to-string nm))))))
          (setq k (1+ k)))
      )
    )
  )
)

(defun WB-ScanBlocks (doc / blks n k b nm isx)
  (setq blks (vl-catch-all-apply 'vla-get-Blocks (list doc)))
  (if (not (vl-catch-all-error-p blks))
    (progn
      (setq n (vl-catch-all-apply 'vla-get-Count (list blks)) k 0)
      (if (numberp n)
        (while (< k n)
          (setq b   (vl-catch-all-apply 'vla-item (list blks k))
                nm  (vl-catch-all-apply 'vla-get-Name (list b))
                isx (vl-catch-all-apply 'vla-get-IsXRef (list b)))
          (if (and (not (vl-catch-all-error-p nm))
                   (not (vl-catch-all-error-p isx))
                   (eq isx :vlax-false)
                   (not (WB-StartsWith (vl-princ-to-string nm) "*")))
            (WB-ScanContainer b (strcat "Block:" (vl-princ-to-string nm))))
          (setq k (1+ k)))
      )
    )
  )
)

;; whatever the ActiveX enumerator skips, a selection-set sweep still finds.
;; measured on a real sheet: ModelSpace reported 798 objects, vlax-for handed
;; back 660, and the two room names that never got a label were inside the gap.
;; the handle dedupe in WB-ScanOne makes a second visit free.
(defun WB-CollFor (doc en / nm lys blk ent)
  (setq ent (vl-catch-all-apply 'entget (list en)))
  (setq nm (if (and (not (vl-catch-all-error-p ent)) ent)
             (cdr (assoc 410 ent))))
  (if (or (null nm) (equal nm "Model"))
    (vla-get-ModelSpace doc)
    (progn
      (setq lys (vl-catch-all-apply 'vla-get-Layouts (list doc)))
      (if (vl-catch-all-error-p lys)
        (vla-get-ModelSpace doc)
        (progn
          (setq blk (vl-catch-all-apply 'vla-Item (list lys nm)))
          (setq blk (if (vl-catch-all-error-p blk)
                      nil
                      (vl-catch-all-apply 'vla-get-Block (list blk))))
          (if (or (null blk) (vl-catch-all-error-p blk))
            (vla-get-ModelSpace doc)
            blk))))))

(defun WB-ScanSel (doc / ss i n en o r ly)
  (setq ss (vl-catch-all-apply 'ssget (list "_X")))
  (if (and (not (vl-catch-all-error-p ss)) ss)
    (progn
      (setq n (sslength ss) i 0)
      (while (< i n)
        (setq en (ssname ss i)
              o  (vl-catch-all-apply 'vlax-ename->vla-object (list en)))
        (if (and o (not (vl-catch-all-error-p o)))
          (progn
            ;; our own labels come back in this sweep every run: skip them
            ;; before they can be counted as a rejected layer
            (setq ly (vl-catch-all-apply 'vla-get-Layer (list o)))
            (setq ly (if (vl-catch-all-error-p ly) "" (vl-princ-to-string ly)))
            (if (member ly WB-OUT-LAYERS)
              nil
              (progn
                (setq WB-SCAN-N (1+ WB-SCAN-N))
                (setq r (vl-catch-all-apply 'WB-ScanOne
                                            (list o (WB-CollFor doc en)
                                                  "SelectionSweep" nil)))
                (if (vl-catch-all-error-p r)
                  (setq WB-SCAN-ERR (1+ WB-SCAN-ERR)))))))
        (setq i (1+ i)))
      (sssetfirst nil nil)))
)

(defun WB-Scan (doc / n)
  (setq WB-RECS nil WB-SEEN nil WB-EMPTY nil WB-SWEEP-0 0 WB-SCAN-N-SW 0
        WB-SCAN-ERR 0 WB-FALLBACK-CNT 0
        WB-BILINGUAL-CNT 0 WB-SCAN-N 0 WB-SCAN-TXT 0
        WB-RJ-EMPTY 0 WB-RJ-LAY 0 WB-RJ-GEOM 0 WB-RJ-SIZE 0
        WB-RJ-HGT 0 WB-RJ-BOX 0 WB-HGT-FB 0 WB-GF-STAT nil WB-GF "none"
        WB-CF "none" WB-PROBE-N 0 WB-TSC 1.0)
  (WB-ScanContainer (vla-get-ModelSpace doc) "ModelSpace")
  (WB-ScanLayouts doc)
  (if WB-SCAN-BLOCKS (WB-ScanBlocks doc))
  (setq WB-SWEEP-0 (length WB-RECS))
  (setq WB-SCAN-N-SW WB-SCAN-N)
  (WB-ScanSel doc)
  (setq WB-RECS (reverse WB-RECS)
        n (length WB-RECS))
  (WB-Log (strcat "scan: examined=" (itoa WB-SCAN-N)
                  "  text-like=" (itoa WB-SCAN-TXT)
                  "  errors=" (itoa WB-SCAN-ERR)))
  ;; the enumerator and the selection set are two different doors into the same
  ;; room; this line says whether they disagreed, which used to be invisible
  (WB-Log (strcat "scan: selection sweep walked " (itoa (- WB-SCAN-N WB-SCAN-N-SW))
                  "  extra object(s), " (itoa (- n WB-SWEEP-0))
                  "  extra text(s)"))
  (WB-Log (strcat "scan: rejected - empty=" (itoa WB-RJ-EMPTY)
                  "  layer=" (itoa WB-RJ-LAY)
                  "  no-geom=" (itoa WB-RJ-GEOM)
                  "  zero-box=" (itoa WB-RJ-SIZE)
                  "  zero-height=" (itoa WB-RJ-HGT)
                  "  out-of-box=" (itoa WB-RJ-BOX)))
  (if (> WB-HGT-FB 0)
    (WB-Log (strcat "scan: height taken from the measured box for "
                    (itoa WB-HGT-FB) " annotative text(s)")))
  (foreach x (reverse WB-GF-STAT)
    (WB-Log (strcat "scan: no-geom stopped at " (car x) " = " (itoa (cdr x)))))
  ;; a filter that exists in this drawing cannot be detected as "foreign", so
  ;; always state whether it is on: a blocked run must never look like a bug
  (if WB-ONLY-LAYERS
    (WB-Log (strcat "scan: layer filter is ON: "
                    (vl-princ-to-string WB-ONLY-LAYERS)
                    (if WB-FILTER-OFF
                      "  (ignored - none of them exist here)"
                      "  (WBEXP re-pick resets it)"))))
  n
)

;; ======================================================================
;;  writing
;; ======================================================================
;; returns T on success, nil on failure
;; ======================================================================
;;  writing
;; ======================================================================
;; create one TEXT entity and put it on LAYER; returns its entity name.
;; vla-AddText takes (TextString, InsertionPoint, Height) in that order -
;; passing them in another order fails silently through the error wrapper,
;; so entmakex is kept as a second route.
;; set a group in a DXF list, inserting it after the AcDbText marker when the
;; group is not there yet (entmake omits default groups such as 72 / 11)
(defun WB-DxfSet (ed code val / old out done)
  (setq old (assoc code ed))
  (if old
    (subst (cons code val) old ed)
    (progn
      (setq out nil done nil)
      (foreach x ed
        (setq out (cons x out))
        (if (and (not done) (= (car x) 100) (equal (cdr x) "AcDbText"))
          (progn (setq out (cons (cons code val) out)) (setq done T))))
      (if done
        (reverse out)
        (append ed (list (cons code val))))))
)

;; force a freshly created TEXT to be centred about PT.
;; 72 = 1 (centre) + group 11 = PT is what AutoCAD itself uses, so the result
;; is exact whatever the font is - measuring the width of a brand new entity
;; returns a stale zero box and silently produced a half width offset.
(defun WB-SetCentre (nm pt / ed)
  (setq ed (entget nm))
  (if ed
    (progn
      (setq ed (WB-DxfSet ed 72 1))
      (setq ed (WB-DxfSet ed 11 pt))
      (setq ed (WB-DxfSet ed 10 pt))
      (entmod ed)
      (entupd nm)
      ;; read it back: a silent refusal here is exactly the bug that put every
      ;; english label half a word to the right
      (setq ed (entget nm))
      (if (and ed (equal (cdr (assoc 72 ed)) 1)) T nil))
    nil)
)

;; create one centred TEXT entity on LAYER.
;; ActiveX AddText is used first because it honours the container: entmake
;; always writes into the current space, which would move text out of a block
;; definition or out of paper space.  entmake stays as the fallback, and the
;; centring is applied afterwards through DXF groups so both routes agree.
;; texts whose text property came back empty, restricted to the layers we
;; finally used.  Nothing else in the report can show this gap: such a text is
;; neither translated, nor a miss, nor ignored - it simply is not there.


(defun WB-AddOne (blkobj pt h txt layer rot / res o nm sty)
  (setq sty (if (tblsearch "STYLE" WB-STYLE) WB-STYLE nil))
  (setq res (vl-catch-all-apply 'vla-AddText
              (list blkobj txt (vlax-3d-point pt) h)))
  (cond
    ((or (vl-catch-all-error-p res) (null res))
     (if (vl-catch-all-error-p res) (setq WB-WERR (vl-catch-all-error-message res)))
     nil)
    (T
     (setq o res)
     (setq nm (vl-catch-all-apply 'vlax-vla-object->ename (list o)))
     (if (or (vl-catch-all-error-p nm) (null nm))
       (progn (vl-catch-all-apply 'vla-Delete (list o)) nil)
       (progn
         (setq WB-NEW-LABELS (cons nm WB-NEW-LABELS))
         (if (or (vl-catch-all-error-p (vl-catch-all-apply 'vla-put-Layer (list o layer)))
               (vl-catch-all-error-p (vl-catch-all-apply 'vla-put-Color (list o WB-OUT-COLOR)))
               (vl-catch-all-error-p (vl-catch-all-apply 'vla-put-Rotation (list o rot))))
         (progn (WB-DelOne nm) nil)
         (progn
           (if sty (vl-catch-all-apply 'vla-put-StyleName (list o sty)))
           (if (null (WB-SetCentre nm pt)) (setq WB-CTR-FAIL (1+ WB-CTR-FAIL)))
           nm))))))
)

(defun WB-WriteText (blkobj layer en cx maxy hCh cw rot srcLay srcHd
                     / targetW h lines w tw ok c s k ln nm)
  (setq targetW (* cw WB-WIDTH-K)
        h (* hCh WB-HEIGHT-K)
        lines (list en)
        w (WB-TBox en h))
  (if (and w (> w targetW))
    (progn
      (setq lines (WB-TwoLines en) w 0.0)
      (foreach ln lines
        (setq tw (WB-TBox ln h))
        (if (and tw (> tw w)) (setq w tw)))
      (if (> (length lines) 1) (setq WB-WRAP-CNT (1+ WB-WRAP-CNT)))
      (if (and w (> w targetW))
        (progn
          (setq h (* h (/ targetW w)))
          (if (< h (* hCh WB-MIN-K)) (setq h (* hCh WB-MIN-K)))
          (setq WB-SHRINK-CNT (1+ WB-SHRINK-CNT)))
      )
    )
  )
  ;; the anchor we write is the BOTTOM of the text cell (group 72 = 1 puts group
  ;; 11 at the baseline, and the cell grows h above it), so the visible gap is
  ;; (offset - h).  Measured on a finished drawing: a Chinese text of h=330 had
  ;; its English cell top 99.0 below it -> gap exactly h*0.30, i.e. the old code
  ;; really produced "gap = height x WB-GAP-K".  To keep the same gap above the
  ;; Chinese the offset is therefore only (height x WB-GAP-K), not plus h.
  (setq c (cos rot) s (sin rot)
        k (* hCh WB-GAP-K)
        ok T)
  ;; mirror of the old "under" placement: up along the text angle is
  ;; (-sin, cos).  Two lines are walked backwards so the first half stays the
  ;; UPPER one and the pair still reads top to bottom.
  (foreach ln (reverse lines)
    (setq nm (WB-AddOne blkobj
                        (list (- cx (* k s)) (+ maxy (* k c)) 0.0)
                        h ln layer rot))
    (if (null nm) (setq ok nil))
    ;; stamp the source layer, so a later run knows which layer this line
    ;; belongs to and can spare it when that layer is not being rewritten
    (if nm
      (progn
        (if (not (WB-TagSet nm srcLay srcHd)) (setq ok nil))))
    (setq k (+ k (* h 1.3)))
  )
  ok
)

;; write one classified record (english lives at index 12, top edge at 11)
(defun WB-WriteRec (r layer)
  (WB-WriteText (nth 2 r) layer (nth 12 r)
                (nth 6 r) (nth 11 r) (nth 9 r) (nth 8 r) (nth 10 r) (nth 4 r) (nth 0 r))
)



;; ======================================================================
;;  commands
;; ======================================================================






;; A room-name layer is recognisable without being told: the agreed table
;; answers most of its texts.  An annotation layer, a title block or a
;; dimension layer holds text the table has never heard of, so the rate stays
;; near zero.  Only texts the TABLE itself recognised count as evidence -
;; words that fell through to the AI table prove nothing, because the AI
;; answers anything.




;; remove our own previous output, in model space and in the active layout.
;; a locked WB layer would make ERASE stop and ask, which looks like a hang, so
;; unlock the three of them first - they are ours to begin with.

;; Provenance is mandatory for all new labels. Untagged entities are never
;; removed or recoloured automatically, even on a legacy output layer.
(defun WB-TagApp ()
  (if (not (tblsearch "APPID" "WBTRANS")) (regapp "WBTRANS"))
)

(defun WB-TagData (en / d x a b)
  (setq d (if en (vl-catch-all-apply 'entget (list en '("WBTRANS"))) nil))
  (if (and d (not (vl-catch-all-error-p d))
           (= (cdr (assoc 0 d)) "TEXT")
           (WB-InList (cdr (assoc 8 d)) WB-OUT-LAYERS))
    (progn
      (setq x (cadr (assoc -3 d)))
      (if (and x (= (car x) "WBTRANS")
               (= (length x) 3)
               (= (car (cadr x)) 1000) (= (car (caddr x)) 1000))
        (progn
          (setq a (cdr (cadr x)) b (cdr (caddr x)))
          (if (and (/= a "") (/= b "")) (list a b) nil))
        nil))
    nil)
)

(defun WB-TagSet (en lay hd / d result)
  (if (and en lay hd (/= lay "") (/= hd ""))
    (progn
      (WB-TagApp)
      (setq d (entget en))
      (if d
        (progn
          (setq result (vl-catch-all-apply 'entmod
                       (list (append d (list (list -3 (list "WBTRANS" (cons 1000 lay) (cons 1000 hd))))))))
          (and result (not (vl-catch-all-error-p result))
               (equal (WB-TagData en) (list lay hd))))
        nil))
    nil)
)

(defun WB-DelOne (e / o result)
  (setq o (vl-catch-all-apply 'vlax-ename->vla-object (list e)))
  (if (and o (not (vl-catch-all-error-p o)))
    (setq result (vl-catch-all-apply 'vla-Delete (list o)))
    (setq result (vl-catch-all-apply 'entdel (list e))))
  (and (not (vl-catch-all-error-p result)) (null (entget e)))
)

;; Enumerate all local block records, including layout records. Never visit
;; external references. Collect before editing so enumeration is not mutated.
(defun WB-CollectOwned (doc keep / result b obj en tag lay isx)
  (setq result nil)
  (vlax-for b (vla-get-Blocks doc)
    (setq isx (vl-catch-all-apply 'vla-get-IsXRef (list b)))
    (if (eq isx :vlax-false)
      (vlax-for obj b
        (setq lay (WB-Prop obj 'Layer))
        (if (and lay (WB-InList lay WB-OUT-LAYERS))
          (progn
            (setq en (vl-catch-all-apply 'vlax-vla-object->ename (list obj)))
            (if (and en (not (vl-catch-all-error-p en)))
              (progn
                (setq tag (WB-TagData en))
                (if (and tag (or (null keep) (WB-InList (car tag) keep)))
                  (setq result (cons en result))))))))))
  result
)

(defun WB-LayerWritable (doc lay / l)
  (setq l (vl-catch-all-apply 'vla-Item (list (vla-get-Layers doc) lay)))
  (if (vl-catch-all-error-p l) nil
    (and (eq (vl-catch-all-apply 'vla-get-Lock (list l)) :vlax-false)
         (eq (vl-catch-all-apply 'vla-get-Freeze (list l)) :vlax-false)))
)



;; Stage new labels first. Only after ALL creations succeed delete the old
;; tagged labels. Never unlock a user's layer or change its colour. A failed
;; delete is reported; the undo group remains available for manual rollback.
;; Returns (written failed removed). A nil KEEP means all tagged labels.
(defun WB-ReplaceRecords (doc records keep / previous undook err cnt fail removed
                                  r e ready WB-NEW-LABELS res)
  (setq WB-NEW-LABELS nil cnt 0 fail 0 removed 0 ready T
        WB-WRAP-CNT 0 WB-SHRINK-CNT 0 WB-EMK-CNT 0 WB-CTR-FAIL 0 WB-WERR nil)
  (setq previous (vl-catch-all-apply 'WB-CollectOwned (list doc keep)))
  (if (vl-catch-all-error-p previous)
    (setq ready nil fail 1)
    (foreach e previous
      (if (not (WB-LayerWritable doc (cdr (assoc 8 (entget e)))))
        (setq ready nil fail 1))))
  (if (and records (tblsearch "LAYER" WB-LAYER) (not (WB-LayerWritable doc WB-LAYER)))
    (setq ready nil fail 1))
  (if (not ready)
    (WB-Log "ABORT: output layer is locked/frozen or cannot be enumerated; drawing not edited.")
    (progn
      (setq undook (vl-catch-all-apply 'vla-StartUndoMark (list doc)))
      (if (vl-catch-all-error-p undook)
        (progn (setq fail 1) (WB-Log "ABORT: could not start undo group."))
        (progn
          (setq err (vl-catch-all-apply
            '(lambda ()
               (if (and records (not (WB-EnsureLayer doc WB-LAYER WB-OUT-COLOR)))
                 (setq fail 1))
               (foreach r records
                 (if (= fail 0)
                   (progn
                     (setq res (vl-catch-all-apply 'WB-WriteRec (list r WB-LAYER)))
                     (if (and res (not (vl-catch-all-error-p res)))
                       (setq cnt (1+ cnt)) (setq fail (1+ fail))))))) nil))
          (if (vl-catch-all-error-p err) (setq fail (1+ fail)))
          (if (> fail 0)
            (progn
              (foreach e WB-NEW-LABELS
                (if (and (entget e) (not (WB-DelOne e))) (WB-Log "WARNING: new label rollback failed; use U.")))
              (setq cnt 0)
              (WB-Log "Creation failed; old labels retained. Review and use U if needed."))
            (foreach e previous
              (if (WB-DelOne e) (setq removed (1+ removed)) (setq fail (1+ fail)))))
          (vl-catch-all-apply 'vla-EndUndoMark (list doc))))))
  (if (> fail 0) (WB-Log "WARNING: review result; do not save until verified."))
  (list cnt fail removed)
)



;; ======================================================================
;;  three step workflow:  WBEXP  ->  edit WB_JOB.csv  ->  WBIMP
;; ======================================================================
;; WBEXP is step 1: it dumps every Chinese text of the layers the user points
;; at into a CSV and draws nothing.  One pick can cover several layers - drag a
;; window around the labels and all of them are exported in one table.  No
;; table is loaded, so a missing dictionary can never block the export.
;; WBIMP is step 3: it reads the same CSV back and hangs the
;; English above each text, addressed by HANDLE.
;;
;; Why a handle and not the text itself: the old one-shot run matched by
;; string, so a text that the enumerator skipped in one round and found in the
;; next looked like a missing translation, and two identical room names could
;; not be told apart.  A handle is unique in the drawing and survives a save,
;; a re-open and a purge, so step 3 always lands on exactly the text step 1
;; measured.  All the judgement - is this Chinese, is it already bilingual,
;; what does it mean - moves to step 2, where it can be read, argued with and
;; corrected in Excel instead of being buried inside a scan.
;;
;; WB_JOB.csv columns (ANSI / GBK, CRLF, edit it in Excel):
;;   id,handle,space,type,layer,chinese,english,source,cx,bottom,width,height,rotation,top
;;   english empty       -> step 3 writes the "no english" marker
;;   source table        -> layer WB-EN
;;   source ai           -> same layer, recorded as AI
;;   source skip         -> left alone, no label at all
;; All four end up the same colour on purpose (WB-OUT-COLOR): the `source`
;; column is the only place the table/AI split is meant to be read.
;; The xywhrt columns are what step 1 measured.  Step 3 re-reads the live box
;; of the handle, so a label follows its text if the text was moved; the size
;; always comes from the table, so a re-run never changes the type size.

;; trim the trailing separator: DWGPREFIX already ends with a backslash, and a
;; path built as "dir\" + "/WB_JOB.csv" opens fine but comes back from
;; findfile with a doubled separator, which then fails every string compare
;; against it.  92 is the backslash, spelled this way because AutoLISP does not
;; escape "\" and a two-character literal is the easiest thing to get wrong.
(defun WB-DirOf (d / n sep)
  (setq sep (chr 92)
        n   (strlen d))
  (while (and (> n 1) (member (substr d n 1) (list sep "/")))
    (setq d (substr d 1 (1- n)) n (1- n)))
  (strcat d "/")
)

;; The table belongs to ONE drawing.  A handle is only meaningful inside the
;; drawing it was read from, so two drawings must never share a table:
;; exporting a second drawing into the first one's table would hand WBIMP
;; handles that address other entities, and the English would land on the wrong
;; text.  Hence the table is named after the drawing and sits next to it, and
;; there is no fallback to a shared folder - a missing table means "run WBEXP
;; again", which is the safe answer, not a silent reuse of other handles.
(defun WB-JobDir (/ d)
  (setq d (getvar "DWGPREFIX"))
  (if (= d "") (setq d "."))
  (WB-DirOf d)
)

;; DWGNAME is the full file name, extension included; an unsaved drawing is
;; "Drawing1.dwg" and its table lands in the default save folder, which is
;; exactly where a later save would put the drawing too
(defun WB-JobStem (/ s b)
  (setq s (getvar "DWGNAME"))
  (if (or (null s) (= s "")) (setq s "drawing"))
  (setq b (vl-catch-all-apply 'vl-filename-base (list s)))
  (if (or (vl-catch-all-error-p b) (null b) (= b "")) (setq b s))
  b
)

(defun WB-JobPath ()
  (strcat (WB-JobDir) (WB-JobStem) "_WB_JOB.csv")
)



;; read the whole table.  Every row comes back as
;;   (handle space type layer chinese english source cx bottom w h rot top scope)
;; scope is "1" when the layer is part of this round and "0" when it is only
;; carried along; a table written before that column existed reads as all "1".
;; a row with a wrong column count is counted and dropped, never guessed at:
;; shifting a table by one column is how an English line ends up on the wrong
;; room, and that is worse than a visible warning.
(defun WB-JobRead (/ p fp line f first map bad legacy hd seen nums v good sc)
  (setq p (WB-JobPath) map nil bad 0 first T seen nil WB-JOB-INVALID nil)
  (if (= (getvar "DWGTITLED") 0)
    (setq bad (1+ bad))
    (if (findfile p)
    (progn
      (setq fp (open p "r"))
      (if fp
        (progn
          (while (setq line (read-line fp))
            (setq f (WB-ParseCSV line))
            (cond
              (first
               (setq first nil)
               (cond
                 ((equal f '("id" "handle" "space" "type" "layer" "chinese" "english" "source" "cx" "bottom" "width" "height" "rotation" "top" "scope")) (setq legacy nil))
                 ((equal f '("id" "handle" "space" "type" "layer" "chinese" "english" "source" "cx" "bottom" "width" "height" "rotation" "top")) (setq legacy T))
                 (T (setq bad (1+ bad)))))
              ((= (WB-Trim line) "") nil)
              (T
               (setq hd (strcase (WB-Trim (if (nth 1 f) (nth 1 f) "")))
                     sc (if legacy "1" (nth 14 f))
                     good (and (= (length f) (if legacy 14 15))
                               (/= hd "") (not (member hd seen))
                               (not (wcmatch hd "*[~0-9A-F]*"))
                               (member sc '("0" "1"))
                               (member (nth 7 f) '("" "table" "ai" "rule" "skip" "approved" "human" "memory" "dict" "terms"))
                               (/= (nth 0 f) "") (/= (nth 2 f) "") (/= (nth 3 f) "")
                               (/= (nth 4 f) "") (/= (nth 5 f) "")) nums nil)
               (if good
                 (foreach v (WB-Sub f 8 6)
                   (setq v (vl-catch-all-apply 'distof (list v 2)))
                   (if (and v (not (vl-catch-all-error-p v)) (numberp v))
                     (setq nums (append nums (list v))) (setq good nil))))
               (if (and good (= (length nums) 6) (> (nth 2 nums) 0.0) (> (nth 3 nums) 0.0))
                 (progn
                   (setq seen (cons hd seen))
                   (setq map (cons (append (WB-Sub f 1 7) nums (list sc)) map)))
                 (setq bad (1+ bad))))))
          (close fp))
        (setq bad (1+ bad))))))
  (if (> bad 0)
    (progn
      (setq WB-JOB-INVALID T)
      (WB-Log (strcat "ABORT: invalid job table, " (itoa bad) " invalid header/row(s); re-export or repair."))
      nil)
    (reverse map))
)

;; one CSV field, quoted, so a comma inside a room name cannot shift columns
(defun WB-Csvq (s / r i n ch)
  (setq r "" i 1 n (strlen s))
  (while (<= i n)
    (setq ch (substr s i 1))
    (if (= ch "\"")
      (setq r (strcat r "\"\""))
      (setq r (strcat r ch)))
    (setq i (1+ i)))
  (strcat "\"" r "\"")
)

(defun WB-JobLine (fp id rec)
  (write-line
    (strcat (itoa id)
            "," (WB-Csvq (nth 0 rec))
            "," (WB-Csvq (nth 1 rec))
            "," (WB-Csvq (nth 2 rec))
            "," (WB-Csvq (nth 3 rec))
            "," (WB-Csvq (nth 4 rec))
            "," (WB-Csvq (nth 5 rec))
            "," (WB-Csvq (nth 6 rec))
            "," (rtos (nth 7 rec) 2 6)
            "," (rtos (nth 8 rec) 2 6)
            "," (rtos (nth 9 rec) 2 6)
            "," (rtos (nth 10 rec) 2 6)
            "," (rtos (nth 11 rec) 2 6)
            "," (rtos (nth 12 rec) 2 6)
            "," (WB-Csvq (nth 13 rec)))
    fp)
)

;; replace the scope field of a record that came straight out of the old table
(defun WB-JobScope (rec v)
  (append (reverse (cdr (reverse rec))) (list v))
)

;; live text of a text entity, needed to tell a still valid table row from a
;; stale one.  TArch objects answer 'Text, plain TEXT/MTEXT answer
;; 'TextString or 'Contents.
(defun WB-TextOf (en / o v ty ed)
  (setq o (vl-catch-all-apply 'vlax-ename->vla-object (list en)))
  (if (not (vl-catch-all-error-p o))
    (progn
      (setq ty (WB-Prop o 'ObjectName))
      (setq v (cond ((= ty "TDbDrawingName") (WB-Prop o 'NameText))
                    ((member ty '("TDbText" "TDbMText")) (WB-Prop o 'Text))
                    ((member ty '("AcDbText" "AcDbMText")) (WB-Prop o 'TextString))))
      (if (or (null v) (= v ""))
        (setq v (or (WB-Prop o 'TextString) (WB-Prop o 'Contents) (WB-Prop o 'NameText))))
      (if (or (null v) (= v ""))
        (progn (setq ed (entget en)) (setq v (cdr (assoc 1 ed)))))
      (if (and v (= (type v) 'STR)) (vl-string-translate "\r\n" "  " v) nil))
    nil)
)

(defun WB-EntByHandle (hd / en)
  (if (or (null hd) (= hd ""))
    nil
    (progn
      (setq en (vl-catch-all-apply 'handent (list hd)))
      (if (or (vl-catch-all-error-p en) (null en)) nil en)))
)

;; the container a label has to be created in: model space, a paper space
;; layout, or a block definition.  group 410 is the layout name for a plain
;; entity and the BLOCK name for an entity inside a block, so both have to be
;; tried - WB-CollFor only knew layouts and dropped every block row into model
;; space, which silently put block labels in the wrong place.
(defun WB-ContFor (doc en / ed owner o isx)
  (setq ed (entget en) owner (cdr (assoc 330 ed)))
  (if owner
    (progn
      (setq o (vl-catch-all-apply 'vlax-ename->vla-object (list owner)))
      (if (and o (not (vl-catch-all-error-p o))
               (vlax-method-applicable-p o 'AddText))
        (progn
          (setq isx (vl-catch-all-apply 'vla-get-IsXRef (list o)))
          (if (eq isx :vlax-false) o nil))
        nil))
    nil)
)

(defun WB-LiveBox (hd fallback / en o bb rot bt hh)
  (setq en (WB-EntByHandle hd)
        o  nil)
  (if en
    (progn
      (setq o (vl-catch-all-apply 'vlax-ename->vla-object (list en)))
      (if (vl-catch-all-error-p o) (setq o nil))))
  (if o (setq bb (vl-catch-all-apply 'WB-AxBox (list o))))
  (if (vl-catch-all-error-p bb) (setq bb nil))
  (if (and o (null bb))
    (progn
      (setq bb (vl-catch-all-apply 'WB-Geom (list o (WB-Prop o 'ObjectName))))
      (if (vl-catch-all-error-p bb) (setq bb nil))))
  (if (and bb (> (nth 2 bb) (nth 0 bb)) (> (nth 3 bb) (nth 1 bb)))
    (progn
      (setq rot (vl-catch-all-apply 'WB-PropNum (list o '(Rotation))))
      (if (or (vl-catch-all-error-p rot) (not (numberp rot)))
        (setq rot (nth 4 fallback)))
      (if (equal (float rot) 360.0 1e-6) (setq rot 0.0))
      (setq bt (nth 1 bb)
            hh (nth 3 fallback))
      (list (/ (+ (nth 0 bb) (nth 2 bb)) 2.0) bt (nth 2 fallback) hh rot (nth 3 bb)))
    nil)
)

;; ---------------------------------------------------------------- step 1
;; join a layer list for the command line and for the report
(defun WB-Layers2Str (lst / s r)
  (setq s "")
  (foreach r lst (setq s (strcat s (if (= s "") "" ", ") r)))
  s
)

;; The layers of the texts the user picks.  A window drag and several single
;; clicks both work, so one export covers a drawing whose labels sit on more
;; than one layer.
;; Text this tool wrote itself is ignored on purpose: WB-EN plus the two layer
;; names an older build used are output layers, exporting them would turn
;; last run's English into this run's source.
;; ssget, not (command ...): a command call trips the Tianzheng reactor and
;; swallows the keyboard - that is what broke the earlier versions.
(defun WB-PickLayers (/ ss i e lay out)
  (setq out nil)
  ;; the DXF name of a Tianzheng text is NOT the ActiveX class name the scan
  ;; reports (TDbText), so a filter listing "TDbText" matches nothing and every
  ;; click answers "0 found".  Wildcards cover both spellings, and if even they
  ;; find nothing the plain select is used: the layer is the only thing wanted
  ;; here, and the export itself drops whatever holds no readable Chinese.
  (setq ss (ssget (list (cons 0 "*TEXT*,TDb*,TCH*,*PROXY*,ATTRIB"))))
  (if (null ss)
    (progn
      (princ "\n[WBEXP] that pick held no text.  Select anything lying on the layer")
      (princ "\n        instead - a frame over the area is easiest - or Enter again")
      (princ "\n        to keep the layer remembered from last time.")
      (setq ss (ssget))))
  (if ss
    (progn
      (setq i 0)
      (while (< i (sslength ss))
        (setq e   (ssname ss i)
              lay (cdr (assoc 8 (entget e))))
        (if (and lay (/= lay "")
                   (not (WB-InList lay WB-OUT-LAYERS))
                   (not (WB-InList lay out)))
          (setq out (append out (list lay))))
        (setq i (1+ i)))))
  out
)

(defun WB-JobTemp ()
  (vl-filename-mktemp "wbjob" (WB-JobDir) ".tmp")
)

(defun WB-RenameSafe (from to / result)
  (setq result (vl-catch-all-apply 'vl-file-rename (list from to)))
  (and result (not (vl-catch-all-error-p result)))
)

;; Same-directory staging and a uniquely named backup. AutoLISP cannot do a
;; cross-file transaction; if the final rename fails, restore the old table.
(defun WB-CommitCSV (temp path / bak moved ok)
  (setq moved nil ok nil)
  (if (findfile path)
    (progn
      (setq bak (strcat path ".bak_" (vl-filename-base temp)))
      (setq moved (WB-RenameSafe path bak))
      (if moved
        (progn
          (setq ok (WB-RenameSafe temp path))
          (if ok
            (WB-Log (strcat "Previous CSV backup: " bak))
            (progn
              (if (not (WB-RenameSafe bak path))
                (WB-Log (strcat "Restore manually from " bak)))
              (WB-Log "Table update failed; original data retained or recoverable from backup."))))
        (WB-Log "Cannot move old CSV (locked/open?); old file not replaced.")))
    (setq ok (WB-RenameSafe temp path)))
  (if (not ok) (WB-Log (strcat "Table not committed; staged file: " temp)))
  ok
)

(defun WB-JobCommit (temp)
  (WB-CommitCSV temp (WB-JobPath))
)

;; Reject spreadsheet formula-like English. Source text must remain exact for
;; handle/identity checks; formula-like source keys are excluded from pairs.
(defun WB-FormulaLike (text / s)
  (setq s (WB-Trim text))
  (and (/= s "") (member (substr s 1 1) '("=" "+" "-" "@")))
)

(defun c:WBEXP (/ doc sav lays keep bad cnt lay recs fp n nw nn nadd ndrop nchg
                 nkeep hdd old en src hs cjk lat r o oe nin nout sc nopen temp)
  (vl-load-com)
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (princ "\n[WBEXP] step 1 of 3: dump the layers you point at to WB_JOB.csv. Nothing is drawn.")
  (WB-LoadLayerFilter)
  (setq sav WB-ONLY-LAYERS)
  (princ "\n[WBEXP] pick the text(s) that sit on the layers to export:")
  (princ "\n        drag a window around the labels, or click several, then Enter.")
  (princ "\n        these layers ARE the range - only they get English on the sheet.")
  (if sav
    (princ (strcat "\n        Enter without picking re-uses: " (WB-Layers2Str sav))))
  (setq lays (WB-PickLayers))
  ;; the pick is the range, not an addition to a remembered one.  Layers that
  ;; are not picked keep their English and keep their rows, but they are out of
  ;; scope, so what gets translated is decided by the user every single run and
  ;; never by a list that quietly grew in an earlier session.
  (if (null lays) (setq lays sav))
  (setq keep nil bad nil)
  (foreach lay lays
    (if (tblsearch "LAYER" lay)
      (setq keep (append keep (list lay)))
      (setq bad  (append bad (list lay)))))
  (cond
    ((null lays)
     (princ "\n[WBEXP] no layer given - nothing done."))
    ((null keep)
     (princ (strcat "\n[WBEXP] not a layer of this drawing: "
                    (WB-Layers2Str bad))))
    (T
     (setq WB-ONLY-LAYERS keep WB-FILTER-OFF nil)
     (WB-SaveLayerFilter)
     (WB-Log (strcat "export layers: " (WB-Layers2Str keep)
                     "  (" (itoa (length keep)) ")"))
     (if bad
       (WB-Log (strcat "  left out    : " (WB-Layers2Str bad)
                       " (no such layer in this drawing)")))
     ;; a plain scan: no dictionary is loaded here on purpose, exporting must
     ;; never be blocked by a table that happens to be missing or unreadable
     (WB-Scan doc)
     (setq recs nil nw 0 nn 0)
     (foreach r WB-RECS
       (setq hdd (nth 0 r))
       (cond
         ((= hdd "") nil)
         ((WB-InList (nth 4 r) WB-OUT-LAYERS) nil)
         (T
          (setq cjk (WB-HasCJK (nth 5 r))
                lat (WB-HasLatin (nth 5 r)))
          (cond
            (cjk
             ;; A Latin acronym is not evidence of an existing translation.
             ;; Export every Chinese-containing text; leave new rows pending.
             (setq recs (cons r recs)))
            (lat (setq nw (1+ nw)))
            (T   (setq nn (1+ nn)))))))
     (setq recs (reverse recs))
     (WB-Log (strcat "readable text : " (itoa (length recs))
                     "   (left out: " (itoa nw) " already latin, "
                     (itoa nn) " number only)"))
     ;; one line per layer: a wrong pick looks exactly like a layer that held
     ;; nothing, and the total alone cannot tell them apart
     (foreach lay keep
       (setq cnt 0)
       (foreach r recs (if (equal (nth 4 r) lay) (setq cnt (1+ cnt))))
       (WB-Log (strcat "  rows on " lay " : " (itoa cnt))))
     (cond
       ((= (length recs) 0)
        (WB-Log (strcat "nothing to export on " (WB-Layers2Str keep) "."))
        (WB-Log "  none of those layers holds readable CJK text - wrong pick?"))
       (T
        ;; read the previous table BEFORE opening the file for writing.
        ;; open "w" truncates the moment it is called, so reading afterwards
        ;; returns an empty file - and an empty "old" silently wipes every
        ;; translation made in an earlier round, which is exactly what happened
        ;; the first time this ran over an already filled table
        (setq old (WB-JobRead))
        (setq temp (if WB-JOB-INVALID nil (WB-JobTemp)))
        (setq fp (if temp (open temp "w") nil))
        (if (null fp)
          (princ (strcat "\n[WBEXP] cannot write " (WB-JobPath)))
          (progn
            (write-line
              "id,handle,space,type,layer,chinese,english,source,cx,bottom,width,height,rotation,top,scope"
              fp)
            (setq n 0 nkeep 0 nadd 0 ndrop 0 nchg 0 nin 0 nout 0 nopen 0)
            (setq hs nil)
            (foreach r recs (setq hs (cons (nth 0 r) hs)))
            (foreach r recs
              (setq hdd (nth 0 r)
                    en  ""
                    src "")
              ;; whatever was translated in an earlier round stays, but only
              ;; while the Chinese it belongs to is unchanged: editing a text
              ;; keeps its handle, so matching on the handle alone would hang
              ;; yesterday's English on today's Chinese.
              (foreach o old
                (if (equal (nth 0 o) hdd)
                  (cond
                    ((equal (WB-Trim (nth 4 o)) (WB-Trim (nth 5 r)))
                     (setq en (nth 5 o) src (nth 6 o)))
                    (T (setq nchg (1+ nchg))))))
              (if (= en "")
                (if (/= src "skip") (setq src ""))
                (setq nkeep (1+ nkeep)))
              (if (and (= en "") (/= src "skip")) (setq nopen (1+ nopen)))
              (setq n (1+ n))
              (WB-JobLine fp n
                          (list hdd (nth 1 r) (nth 3 r) (nth 4 r) (nth 5 r)
                                en src (nth 6 r) (nth 7 r) (nth 8 r)
                                (nth 9 r) (nth 10 r) (nth 11 r) "1"))
              (setq nin (1+ nin)))
            ;; Rows exported in an earlier round whose text was not scanned
            ;; this time.  They stay in the table so a finished translation is
            ;; never thrown away, but their scope follows the pick: a layer
            ;; that is not in this round is written with scope 0 and WBIMP
            ;; will not draw it, while the label already on the sheet stays put.
            (foreach o old
              (if (not (WB-InList (nth 0 o) hs))
                (progn
                  (setq oe (WB-EntByHandle (nth 0 o)))
                  (cond
                    ((null oe) (setq ndrop (1+ ndrop)))
                    ((not (equal (WB-Trim (or (WB-TextOf oe) ""))
                                 (WB-Trim (nth 4 o))))
                     (setq ndrop (1+ ndrop)))
                    (T
                     (setq sc (if (WB-InList (nth 3 o) keep) "1" "0"))
                     (setq n (1+ n))
                     (WB-JobLine fp n (WB-JobScope o sc))
                     (setq nadd (1+ nadd))
                     (if (= sc "1") (setq nin (1+ nin)) (setq nout (1+ nout)))
                     (if (/= (nth 5 o) "") (setq nkeep (1+ nkeep)))
                     (if (and (= sc "1") (= (nth 5 o) "")
                              (/= (nth 6 o) "skip"))
                       (setq nopen (1+ nopen))))))))
            (close fp)
            (if (WB-JobCommit temp)
              (progn
              (WB-Log (strcat "wrote : " (WB-JobPath)))
            (WB-Log (strcat "rows  : " (itoa n)
                            "   already translated: " (itoa nkeep)))
            (if (> nadd 0)
              (WB-Log (strcat "carried : " (itoa nadd)
                              " row(s) from an earlier round")))
            (WB-Log (strcat "in scope : " (itoa nin)
                            "   out of scope: " (itoa nout)
                            " (still in the table, not drawn)"))
            (if (> nchg 0)
              (WB-Log (strcat "changed: " (itoa nchg)
                              " row(s) whose Chinese text changed - retranslate")))
            (if (> ndrop 0)
              (WB-Log (strcat "dropped " (itoa ndrop)
                              " row(s) whose text is gone or no longer matches")))
            (WB-Log (strcat "to translate : " (itoa nopen)))
            (if (> nkeep 0)
              (princ "\n[WBEXP] the rows you translated last time are kept."))
            (princ (strcat "\n[WBEXP] next: fill the english column in " (WB-JobPath)))
            (princ "\n        source=skip means user review required; old RC6 auto-skips")
            (princ "\n        may be cleared in the source column if translation is needed.")
            (princ "\n        then run WBIMP."))
              (WB-Log "Not committed. Recover staged data before continuing."))
          ))
       )
      )
     )
    )
  (princ)
)

;; ---------------------------------------------------------------- step 3
(defun c:WBIMP (/ doc map r enm ed obj ty txt blk box fb rec records keep bad stats hit en src)
  (vl-load-com)
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object))
        map (WB-JobRead) records nil keep nil bad 0)
  (if (or WB-JOB-INVALID (null map))
    (WB-Log "No valid job table. Run WBEXP first.")
    (progn
      (foreach r map
        (if (= (nth 13 r) "1")
          (progn
            (setq enm (WB-EntByHandle (nth 0 r))
                  ed (if enm (entget enm) nil)
                  obj (if ed (vl-catch-all-apply 'vlax-ename->vla-object (list enm)) nil)
                  ty (if (and obj (not (vl-catch-all-error-p obj))) (WB-Prop obj 'ObjectName) nil)
                  txt (if ed (WB-TextOf enm) nil)
                  blk (if ed (WB-ContFor doc enm) nil))
            (if (and ed blk ty txt
                     (equal ty (nth 2 r))
                     (member ty '("AcDbText" "AcDbMText" "TDbText" "TDbMText" "TDbDrawingName"))
                     (equal (cdr (assoc 8 ed)) (nth 3 r))
                     (not (WB-InList (nth 3 r) WB-OUT-LAYERS))
                     (equal (WB-Trim txt) (WB-Trim (nth 4 r))))
              (progn
                (if (not (WB-InList (nth 3 r) keep)) (setq keep (cons (nth 3 r) keep)))
                (if (/= (nth 6 r) "skip")
                  (progn
                    (setq en (nth 5 r) src (nth 6 r)
                          fb (list (nth 7 r) (nth 8 r) (nth 9 r) (nth 10 r) (nth 11 r) (nth 12 r))
                          box (WB-LiveBox (nth 0 r) fb))
                    (if (or (null box) (= (WB-Trim en) "") (WB-HasCJK en) (WB-FormulaLike en))
                      (progn (setq bad (1+ bad)) (WB-Log (strcat "Missing live geometry or invalid English for handle " (nth 0 r))))
                      (progn
                        (setq rec (list (nth 0 r) (nth 1 r) blk ty (nth 3 r) (nth 4 r)
                                        (nth 0 box) (nth 1 box) (nth 2 box) (nth 3 box)
                                        (nth 4 box) (nth 5 box) en src))
                        (setq records (cons rec records)))))))
              (progn (setq bad (1+ bad)) (WB-Log (strcat "Stale source identity: " (nth 0 r))))))))
      (cond
        ((> bad 0) (WB-Log "ABORT: incomplete or stale rows. Drawing unchanged. Re-export and review."))
        ((null keep) (WB-Log "No in-scope rows. Drawing unchanged."))
        (T (setq stats (WB-ReplaceRecords doc (reverse records) keep))
           (WB-Log (strcat "written=" (itoa (car stats)) " failed=" (itoa (cadr stats))
                           " removed=" (itoa (caddr stats))))
           ;; a clean run also saves this round's Chinese-English table next
           ;; to the DWG; it is NOT merged into any dictionary automatically
           (if (and (> (car stats) 0) (= (cadr stats) 0) (= (car stats) (length records)))
             (WB-SavePairs records)
             (WB-Log "PAIRS not updated: no successful complete writing round."))
           (WB-Log "Not saved. Review before saving.")))))
  (princ)
)

;; ======================================================================
;; WB-SavePairs - export this successful WBIMP round, not a reconstruction
;; of historical labels. Record item 5 = verified Chinese, item 12 = English.
;; No other drawing entities are queried. A wrapped label keeps its complete
;; original English text. Conflicting exact Chinese keys are ALL excluded.
;; Python's import additionally checks normalized (NFKC / no whitespace) keys.
;; ======================================================================
(defun WB-PairsFromRecords (records / pairs conflicts unsafe r cn en old)
  (setq pairs nil conflicts nil unsafe 0)
  (foreach r records
    (setq cn (WB-Trim (nth 5 r)) en (WB-Trim (nth 12 r)))
    (cond
      ((or (= cn "") (= en "") (WB-FormulaLike cn) (WB-FormulaLike en)
           (WB-HasCJK en))
       (setq unsafe (1+ unsafe)))
      ((assoc cn conflicts) nil)
      ((setq old (assoc cn pairs))
       (if (not (equal (cdr old) en))
         (progn
           (setq conflicts (cons (cons cn T) conflicts))
           (setq pairs (vl-remove-if '(lambda (x) (equal (car x) cn)) pairs)))))
      (T (setq pairs (cons (cons cn en) pairs)))))
  (list pairs conflicts unsafe)
)

;; Insertion sort preserves all distinct keys without vl-sort deduplication.
(defun WB-PairInsert (e lst / res done y)
  (setq res nil done nil)
  (foreach y lst
    (if (and (not done) (< (car e) (car y)))
      (setq res (cons y (cons e res)) done T)
      (setq res (cons y res))))
  (if (not done) (setq res (cons e res)))
  (reverse res)
)

(defun WB-WritePairsTemp (temp rows / fp result closeResult p)
  (setq fp (vl-catch-all-apply 'open (list temp "w")))
  (if (or (null fp) (vl-catch-all-error-p fp))
    nil
    (progn
      (setq result (vl-catch-all-apply
        '(lambda ()
           (write-line "chinese,english" fp)
           (foreach p rows
             (write-line (strcat (WB-Csvq (car p)) "," (WB-Csvq (cdr p))) fp))
           T) nil))
      (setq closeResult (vl-catch-all-apply 'close (list fp)))
      (and (not (vl-catch-all-error-p result)) result
           (not (vl-catch-all-error-p closeResult)))))
)

(defun WB-SavePairs (records / result pairs conflicts unsafe sorted item path temp)
  (setq result (WB-PairsFromRecords records)
        pairs (car result) conflicts (cadr result) unsafe (caddr result)
        sorted nil)
  (foreach item pairs (setq sorted (WB-PairInsert item sorted)))
  (if conflicts
    (progn
      (WB-Log (strcat "Conflicting Chinese keys excluded from PAIRS: " (itoa (length conflicts))))
      (foreach item conflicts (WB-Log (strcat "  CONFLICT: " (car item))))))
  (if (> unsafe 0)
    (WB-Log (strcat "Unsafe/empty pairs excluded: " (itoa unsafe))))
  (setq path (strcat (WB-JobDir) (WB-JobStem) "_WB_PAIRS.csv"))
  (setq temp (vl-catch-all-apply 'vl-filename-mktemp (list "wbpairs" (WB-JobDir) ".tmp")))
  (cond
    ((or (null temp) (vl-catch-all-error-p temp))
     (WB-Log "PAIRS not updated: cannot stage file. Do not use stale table."))
    ((not (WB-WritePairsTemp temp sorted))
     (WB-Log "PAIRS not updated: staging write failed. Old CSV untouched."))
    ((not (WB-CommitCSV temp path))
     (WB-Log "PAIRS not updated: commit failed. Check backup; do not use stale table."))
    (T
     (WB-Log (strcat "PAIRS this successful round: " (itoa (length sorted)) " candidate terms"))
     (WB-Log (strcat "table: " path))
     (WB-Log "Review drawing AND candidate pairs before adding to dictionary.")
     (WB-Log "CAD U does not restore CSV; discard the candidate table if you undo.")))
  (princ)
)

(WB-LoadLayerFilter)
(princ "\n[WBTRANS] loaded.  Commands:")
(princ "\n          WBEXP    step 1: dump the layers you pick to WB_JOB.csv, draws nothing")
(princ "\n          WBIMP    step 2: read WB_JOB.csv back, draw the English and save the pairs table")
(princ)
