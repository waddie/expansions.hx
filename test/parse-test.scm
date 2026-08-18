;;; parse-test.scm - the command line expansion parser.
;;;
;;; Run from the repository root:
;;;   steel test/parse-test.scm
;;;
;;; Requires the steel-test package in ~/.steel/cogs. Exit code 0 means the
;;; suite passed.

(require "steel-test/test.scm")
(require "../parse.scm")

(define (segments text)
  (let ([r (parse-expansions text)])
    (if (hash-ref r 'ok)
      (hash-ref r 'segments)
      (error "parse failed: " (hash-ref r 'error)))))

;; A segment as a comparable list: ('literal text) or ('expansion kind content).
(define (shape segment)
  (if (segment-literal? segment)
    (list 'literal (segment-text segment))
    (list 'expansion (segment-kind segment) (segment-content segment))))

(define (shapes text) (map shape (segments text)))

(define (parse-error text)
  (let ([r (parse-expansions text)])
    (if (hash-ref r 'ok) #f (hash-ref r 'error))))

(deftest empty-string-has-no-segments
  (is (= '() (shapes ""))))

(deftest plain-text-is-one-literal
  (is (= (list (list 'literal "echo hello")) (shapes "echo hello"))))

(deftest variable-expansion
  (is (= (list (list 'literal "echo ")
          (list 'expansion "" "file_path_absolute"))
       (shapes "echo %{file_path_absolute}"))))

(deftest expansion-between-literals
  (is (= (list (list 'literal "cat ")
          (list 'expansion "" "buffer_name")
          (list 'literal " | wc -l"))
       (shapes "cat %{buffer_name} | wc -l"))))

(deftest kinds-are-read
  (is (= (list (list 'expansion "sh" "echo hi")) (shapes "%sh{echo hi}")))
  (is (= (list (list 'expansion "u" "25CF")) (shapes "%u{25CF}")))
  (is (= (list (list 'expansion "reg" "a")) (shapes "%reg{a}"))))

(deftest all-delimiter-pairs
  (is (= (list (list 'expansion "" "selection")) (shapes "%(selection)")))
  (is (= (list (list 'expansion "" "selection")) (shapes "%[selection]")))
  (is (= (list (list 'expansion "" "selection")) (shapes "%<selection>")))
  (is (= (list (list 'expansion "" "selection")) (shapes "%'selection'")))
  (is (= (list (list 'expansion "" "selection")) (shapes "%\"selection\"")))
  (is (= (list (list 'expansion "" "selection")) (shapes "%|selection|"))))

;; Bracket pairs nest, so the expansion ends at the matching brace.
(deftest brackets-nest
  (is (= (list (list 'expansion "sh" "echo ${x}") (list 'literal " done"))
       (shapes "%sh{echo ${x}} done"))))

;; Same-character delimiters cannot nest: the first one ends it.
(deftest same-char-delimiter-stops-at-first
  (is (= (list (list 'expansion "sh" "echo ") (list 'literal "hi'"))
       (shapes "%sh'echo 'hi'"))))

(deftest double-percent-is-a-literal-percent
  (is (= (list (list 'literal "100% sure")) (shapes "100%% sure"))))

(deftest percent-escape-adjacent-to-expansion
  (is (= (list (list 'literal "%") (list 'expansion "" "language"))
       (shapes "%%%{language}"))))

(deftest missing-delimiter-is-an-error
  (is (= "expansion '%' has no delimiter" (parse-error "echo %")))
  (is (= "expansion '%sh' has no delimiter" (parse-error "echo %sh")))
  (testing "bare percent must be escaped"
    (is (= "expansion '%' has no delimiter" (parse-error "50% off")))))

(deftest unterminated-expansion-is-an-error
  (is (= "unterminated expansion '%{'" (parse-error "echo %{cursor_line")))
  (is (= "unterminated expansion '%sh{'" (parse-error "%sh{echo {}"))))

(run-tests!)
