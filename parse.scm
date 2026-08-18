;; Copyright (C) 2026 Tom Waddington
;; SPDX-License-Identifier: MIT

;;; parse.scm - split a command line into literal text and expansions
;;;
;;; The syntax is Helix's, from helix-core's command line tokenizer: `%%` is a
;;; literal percent, and `%<kind><delimiter>content<delimiter>` is an
;;; expansion. The kind is a run of lowercase letters and may be empty, which
;;; means a variable: `%{cursor_line}`. The others are `%u{25CF}` (Unicode
;;; codepoint), `%sh{echo hi}` (shell command) and `%reg{a}` (register).
;;;
;;; Seven delimiter pairs are accepted, as upstream: (), [], {}, <>, '', "" and
;;; ||. Bracket pairs nest, so `%sh{echo {}}` reads to the last brace; the
;;; three same-character pairs cannot nest and end at the next occurrence.
;;;
;;; Pure list and string work: no Helix bindings, so this loads under the bare
;;; steel CLI and test/parse-test.scm runs headlessly.

(provide parse-expansions
  segment-literal?
  segment-text
  segment-kind
  segment-content)

;; Opening delimiter -> closing delimiter.
(define DELIMITERS
  (hash #\( #\) #\[ #\] #\{ #\} #\< #\> #\' #\' #\" #\" #\| #\|))

;;@doc
;; Parse TEXT into segments, returning a result hash: `'ok #t` with `'segments`
;; on success, `'ok #f` with `'error` on a malformed expansion. Nothing is
;; thrown.
;;
;; A segment is a hash, either a literal run of text (`'kind 'literal`, the
;; text in `'text`) or an expansion (`'kind 'expansion`, the kind string in
;; `'expansion` and the raw contents in `'content`). Adjacent literals are
;; merged, and the empty string parses to no segments at all.
(define (parse-expansions text)
  (walk (string->list text) '() '()))

;;@doc
;; #t when SEGMENT is literal text rather than an expansion.
(define (segment-literal? segment)
  (eq? (hash-ref segment 'kind) 'literal))

;;@doc
;; The text of a literal segment.
(define (segment-text segment)
  (hash-ref segment 'text))

;;@doc
;; The kind of an expansion segment: "" for a variable, or "u", "sh", "reg".
(define (segment-kind segment)
  (hash-ref segment 'expansion))

;;@doc
;; The raw contents of an expansion segment, between its delimiters.
(define (segment-content segment)
  (hash-ref segment 'content))

;;; Internals ;;;

(define (ok segments)
  (hash 'ok #t 'segments segments))

(define (fail message)
  (hash 'ok #f 'error message))

(define (literal-segment chars)
  (hash 'kind 'literal 'text (list->string (reverse chars))))

;; Flush the pending literal (if any) onto the segment list.
(define (flush pending segments)
  (if (null? pending) segments (cons (literal-segment pending) segments)))

;; CHARS is what is left to read, PENDING the literal run being accumulated
;; (reversed), SEGMENTS the finished segments (reversed).
(define (walk chars pending segments)
  (cond
    [(null? chars) (ok (reverse (flush pending segments)))]
    [(and (char=? (car chars) #\%)
        (pair? (cdr chars))
        (char=? (car (cdr chars)) #\%))
      ;; Two percents stand for one literal percent.
      (walk (cdr (cdr chars)) (cons #\% pending) segments)]
    [(char=? (car chars) #\%) (start-expansion (cdr chars) pending segments)]
    [else (walk (cdr chars) (cons (car chars) pending) segments)]))

(define (lowercase-alpha? c)
  (and (char>=? c #\a) (char<=? c #\z)))

;; Split CHARS into the leading run matching PRED and the rest.
(define (span pred chars)
  (let loop ([rest chars] [taken '()])
    (if (and (pair? rest) (pred (car rest)))
      (loop (cdr rest) (cons (car rest) taken))
      (cons (reverse taken) rest))))

;; CHARS begins just after the `%`.
(define (start-expansion chars pending segments)
  (let* ([split (span lowercase-alpha? chars)]
         [kind (list->string (car split))]
         [rest (cdr split)])
    (if (or (null? rest) (not (hash-contains? DELIMITERS (car rest))))
      (fail (string-append "expansion '%" kind "' has no delimiter"))
      (let* ([open (car rest)]
             [close (hash-ref DELIMITERS open)]
             [content (if (char=? open close)
                       (read-until close (cdr rest))
                       (read-balanced open close (cdr rest)))])
        (if (not content)
          (fail (string-append "unterminated expansion '%" kind (string open) "'"))
          (walk (cdr content)
            '()
            (cons (hash 'kind
                   'expansion
                   'expansion
                   kind
                   'content
                   (list->string (car content)))
              (flush pending segments))))))))

;; Read up to the next CLOSE. Returns (content-chars . rest-after-close), or #f
;; when CLOSE never arrives.
(define (read-until close chars)
  (let loop ([rest chars] [taken '()])
    (cond
      [(null? rest) #f]
      [(char=? (car rest) close) (cons (reverse taken) (cdr rest))]
      [else (loop (cdr rest) (cons (car rest) taken))])))

;; As `read-until`, but counting nested OPEN/CLOSE pairs so an expansion can
;; contain balanced brackets.
(define (read-balanced open close chars)
  (let loop ([rest chars] [taken '()] [depth 0])
    (cond
      [(null? rest) #f]
      [(char=? (car rest) close)
        (if (= depth 0)
          (cons (reverse taken) (cdr rest))
          (loop (cdr rest) (cons (car rest) taken) (- depth 1)))]
      [(char=? (car rest) open)
        (loop (cdr rest) (cons (car rest) taken) (+ depth 1))]
      [else (loop (cdr rest) (cons (car rest) taken) depth)])))
