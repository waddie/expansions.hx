;; Copyright (C) 2026 Tom Waddington
;; SPDX-License-Identifier: MIT

;;; expansions.scm - Helix command line expansions, in Steel
;;;
;;; Helix expands `%{cursor_line}` and its siblings for its own typable
;;; commands only. `execute_command_line` splits the rest of the line on
;;; whitespace and hands the raw strings to the scripting engine, so a Steel
;;; command never sees an expanded argument. This resolves them from Steel
;;; instead, against the same editor state and with the same names.
;;;
;;; Everything is returned as data: a result hash with `'ok #t` and `'text`,
;;; or `'ok #f` and `'error`. Nothing is thrown, including from the accessors,
;;; so an unavailable variable is reportable rather than fatal.
;;;
;;; Two deliberate differences from upstream. `%reg{}` reads the register
;;; through `register->value`, which does not see Helix's implicit registers.
;;; `%sh{}` runs under `/bin/sh` because the configured `editor.shell` has a
;;; setter and no getter in Steel.

(require "helix/editor.scm")
(require "helix/static.scm")
(require-builtin helix/core/text as text.)
(require "run-command/run-command.scm")
(require "parse.scm")

(provide
  expand
  expand-variable
  variable-names
  shell-quote)

;;; Results ;;;

(define (ok-text text)
  (hash 'ok #t 'text text))

(define (failed message)
  (hash 'ok #f 'error message))

;; Run THUNK, turning a raised error into a failed result. Accessors reach into
;; editor state that may not exist (no view, no document), and a plugin asking
;; for a variable should get a message, not a backtrace over the editor.
(define (guarded thunk)
  (with-handler (lambda (err) (failed (to-string err))) (thunk)))

;;; Editor state ;;;

(define (current-doc-id)
  (editor->doc-id (editor-focus)))

(define (current-rope)
  (editor->text (current-doc-id)))

;; The document's path, or #f for a scratch buffer.
(define (document-path)
  (cx->current-file))

;; Helix's `%{file_path_absolute}` falls back to the working directory when
;; the buffer has no file.
(define (file-path-absolute)
  (or (document-path) (get-helix-cwd)))

;; Helix shows the path relative to the working directory, and the scratch
;; buffer's name when there is no file.
(define (buffer-name)
  (let ([path (document-path)])
    (if (not path)
      "[scratch]"
      (let ([cwd (get-helix-cwd)])
        (if (and cwd (starts-with-dir? path cwd))
          (substring path (+ (string-length cwd) 1) (string-length path))
          path)))))

(define (starts-with-dir? path dir)
  (let ([prefix (string-append dir "/")])
    (and (> (string-length path) (string-length prefix))
      (equal? (substring path 0 (string-length prefix)) prefix))))

;; No accessor exposes `Document::line_ending`, so it is read off the text: a
;; CRLF document has one in its first chunk. A document too short to tell is
;; reported as LF, which is Helix's default.
(define (line-ending)
  (let* ([rope (current-rope)]
         [len (text.rope-len-chars rope)]
         [head (text.rope->string (text.rope->slice rope 0 (min len 4096)))])
    (if (string-contains? head "\r\n") "\r\n" "\n")))

;; The primary selection's first and last character offsets. The last is one
;; before the range's end: ranges are half-open, so `to` is the character after
;; the selection.
(define (primary-range-chars)
  (let* ([range (selection->primary-range (current-selection-object))]
         [from (range->from range)]
         [to (range->to range)])
    (cons from (max from (- to 1)))))

(define (char->line-number rope char)
  (+ 1 (text.rope-char->line rope char)))

;;; Variables ;;;

;; name -> thunk returning the value as a string. The names and their meanings
;; are Helix's, from helix-view's `Variable` enum.
(define VARIABLES
  (hash "cursor_line"
    (lambda () (number->string (+ 1 (get-current-line-number))))
    "cursor_column"
    (lambda () (number->string (+ 1 (get-current-column-number))))
    "buffer_name"
    (lambda () (buffer-name))
    "file_path_absolute"
    (lambda () (file-path-absolute))
    "line_ending"
    (lambda () (line-ending))
    "current_working_directory"
    (lambda () (get-helix-cwd))
    "workspace_directory"
    (lambda () (find-workspace))
    "language"
    (lambda () (or (editor-document->language (current-doc-id)) "text"))
    "selection"
    (lambda () (current-highlighted-text!))
    "selection_line_start"
    (lambda ()
      (number->string (char->line-number (current-rope)
                       (car (primary-range-chars)))))
    "selection_line_end"
    (lambda ()
      (number->string (char->line-number (current-rope)
                       (cdr (primary-range-chars)))))))

;;@doc
;; The variable names this library resolves, unsorted.
(define (variable-names)
  (hash-keys->list VARIABLES))

;;@doc
;; Resolve one variable by NAME (no `%{}` around it), as a result hash.
(define (expand-variable name)
  (if (not (hash-contains? VARIABLES name))
    (failed (string-append "unknown variable '" name "'"))
    (guarded (lambda ()
              (let ([value ((hash-ref VARIABLES name))])
                (if (string? value)
                  (ok-text value)
                  (failed (string-append "variable '" name "' is unavailable"))))))))

;;; Other expansion kinds ;;;

;; `%u{25CF}`: a hexadecimal Unicode codepoint.
(define (expand-unicode hex)
  (let ([code (string->number hex 16)])
    (if (and code (int? code))
      (guarded (lambda () (ok-text (string (integer->char code)))))
      (failed (string-append "could not read '" hex "' as a codepoint")))))

;; `%sh{echo hi}`: the command's stdout, with one trailing newline trimmed.
;; Helix expands the contents before running them, and so does this.
(define (expand-shell command)
  (let ([inner (expand command)])
    (if (not (hash-ref inner 'ok))
      inner
      (let ([result (run-command (hash-ref inner 'text))])
        (ok-text (trim-one-newline (hash-ref result 'stdout)))))))

(define (trim-one-newline text)
  (let ([len (string-length text)])
    (cond
      [(and (>= len 2) (equal? (substring text (- len 2) len) "\r\n"))
        (substring text 0 (- len 2))]
      [(and (>= len 1) (equal? (substring text (- len 1) len) "\n"))
        (substring text 0 (- len 1))]
      [else text])))

;; `%reg{a}`: the register's values, concatenated as Helix does.
(define (expand-register name)
  (if (not (= (string-length name) 1))
    (failed (string-append "invalid register '" name "': expected one character"))
    ;; `register->value` takes a character, not a one-character string.
    (guarded (lambda ()
              (let ([values (register->value (string-ref name 0))])
                (ok-text (if (list? values) (apply string-append values) "")))))))

;;; The public entry point ;;;

(define (resolve segment)
  (if (segment-literal? segment)
    (ok-text (segment-text segment))
    (let ([kind (segment-kind segment)]
          [content (segment-content segment)])
      (cond
        [(equal? kind "") (expand-variable content)]
        [(equal? kind "u") (expand-unicode content)]
        [(equal? kind "sh") (expand-shell content)]
        [(equal? kind "reg") (expand-register content)]
        [else (failed (string-append "unknown expansion '%" kind "'"))]))))

;; Resolve segments left to right, stopping at the first failure.
(define (resolve-all segments acc)
  (if (null? segments)
    (ok-text acc)
    (let ([piece (resolve (car segments))])
      (if (not (hash-ref piece 'ok))
        piece
        (resolve-all (cdr segments) (string-append acc (hash-ref piece 'text)))))))

;;@doc
;; Expand every `%{...}` in TEXT against the current editor state, returning a
;; result hash: `'ok #t` with the expanded `'text`, or `'ok #f` with an
;; `'error` message. Text without expansions comes back unchanged.
;;
;; Supported: `%{variable}` (see `variable-names`), `%u{25CF}`, `%sh{command}`
;; and `%reg{a}`, with `%%` for a literal percent, in any of Helix's delimiter
;; pairs. Values are inserted raw, as Helix inserts them, so a caller building
;; a shell command still has to quote what it interpolates.
(define (expand text)
  (let ([parsed (parse-expansions text)])
    (if (not (hash-ref parsed 'ok))
      (failed (hash-ref parsed 'error))
      (resolve-all (hash-ref parsed 'segments) ""))))

;;@doc
;; Wrap TEXT in single quotes for `/bin/sh`, escaping any it contains, so an
;; expanded value can be interpolated into a command without word splitting.
(define (shell-quote text)
  (string-append "'"
    (apply string-append
      (map (lambda (c) (if (char=? c #\') "'\\''" (string c)))
        (string->list text)))
    "'"))
