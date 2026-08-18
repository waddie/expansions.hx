(define package-name 'expansions.hx)
(define version "0.1.0")

;; run-command: runs the command inside a `%sh{}` expansion.
(define dependencies
  '((#:name "run-command"
     #:git-url
     "https://github.com/waddie/run-command.scm"
     #:sha
     "cad0e1d5d9126e593f1ccdc031a70a766bf32be0")))
