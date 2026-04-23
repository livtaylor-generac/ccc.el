;;; ccc.el --- Semantic code search via cocoindex-code -*- lexical-binding: t; -*-
;;
;; Author: Olivia Taylor
;; Version: 0.1.0
;; Package-Requires: ((emacs "28.1") (consult "0.35") (marginalia "0.15"))
;; Homepage: https://github.com/livtaylor-generac/ccc.el
;; Keywords: tools, search
;;
;;; Commentary:
;;
;; Semantic code search powered by the cocoindex-code Docker container.
;; Results are presented in the minibuffer via vertico/consult with live
;; buffer preview and marginalia annotations.
;;
;;; Code:

(require 'consult)
(require 'marginalia)

(define-fringe-bitmap 'ccc-range-bar
  (make-vector 40 #b00111000) nil nil '(top periodic))

(defcustom ccc-project-root nil
  "Root directory for ccc commands. Defaults to project root or `default-directory'.")

(defcustom ccc-json-command "ccc-json"
  "Command name or path for the ccc JSON search script.")

(defvar ccc-search-history nil)
(defvar ccc-search-results-limit 10)
(defvar ccc--current-candidates nil)

(defun ccc--parse-results (json-str)
  (mapcar (lambda (r)
            (list :score    (gethash "score"      r)
                  :file     (gethash "file_path"  r)
                  :start    (gethash "start_line" r)
                  :end      (gethash "end_line"   r)
                  :language (gethash "language"   r)
                  :body     (gethash "content"    r)))
          (json-parse-string json-str :array-type 'list)))

(defun ccc--annotate (candidate)
  (when-let (r (cdr (assoc candidate ccc--current-candidates)))
    (marginalia--fields
     ((format "lines %d-%d" (plist-get r :start) (plist-get r :end))
      :face 'marginalia-number)
     ((plist-get r :language)
      :face 'marginalia-type)
     ((format "score %.3f" (plist-get r :score))
      :face 'marginalia-documentation))))

(add-to-list 'marginalia-annotators
             '(ccc-result ccc--annotate builtin none))

(defun ccc-search (query)
  "Semantic code search via cocoindex-code, select result with vertico."
  (interactive "sSearch query: ")
  (let* ((root (or ccc-project-root
                   (when-let (pr (project-current nil))
                     (project-root pr))
                   default-directory))
         (raw  (shell-command-to-string
                (concat ccc-json-command " --format json"
                        " --limit " (int-to-string ccc-search-results-limit)
                        " --project-root " (shell-quote-argument root)
                        " " (shell-quote-argument query))))
         (results (ccc--parse-results raw)))
    (if (null results)
        (message "No results for: %s" query)
      (let* ((candidates
              (mapcar (lambda (r)
                        (cons (format "[%.3f]  %s:%d"
                                      (plist-get r :score)
                                      (plist-get r :file)
                                      (plist-get r :start))
                              r))
                      (sort results (lambda (a b)
                                      (> (plist-get a :score)
                                         (plist-get b :score))))))
             (ccc--current-candidates candidates)
             (table (lambda (str pred action)
                      (if (eq action 'metadata)
                          '(metadata (category . ccc-result))
                        (complete-with-action action (mapcar #'car candidates) str pred))))
             (overlay nil)
             (state (lambda (action candidate)
                      (when overlay
                        (delete-overlay overlay)
                        (setq overlay nil))
                      (when-let (r (and candidate
                                        (cdr (assoc candidate candidates))))
                        (let* ((file  (expand-file-name (plist-get r :file) root))
                               (start (plist-get r :start))
                               (end   (plist-get r :end))
                               (buf   (find-file-noselect file)))
                          (cond
                           ((eq action 'preview)
                            (consult--jump
                             (consult--marker-from-line-column buf start 0))
                            (with-current-buffer buf
                              (let ((beg (progn (goto-char (point-min))
                                                (forward-line (1- start))
                                                (point)))
                                    (fin (progn (forward-line (- end start -1))
                                                (point))))
                                (setq overlay (make-overlay beg fin))
                                (overlay-put overlay 'line-prefix
                                             (propertize " " 'display
                                                         '(left-fringe ccc-range-bar
                                                           font-lock-keyword-face))))))
                           ((eq action 'return)
                            (find-file file)
                            (goto-char (point-min))
                            (forward-line (1- start))
                            (recenter)))))))
             (choice (consult--read
                      table
                      :prompt (format "cocoindex-code search '%s': " query)
                      :history 'ccc-search-history
                      :require-match t
                      :sort nil
                      :category 'ccc-result
                      :state state)))
        (ignore choice)))))
(provide 'ccc)

;;; ccc.el ends here
