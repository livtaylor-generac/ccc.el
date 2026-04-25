;;; ccc.el --- Semantic code search via cocoindex-code -*- lexical-binding: t; -*-
;;
;; Author: Olivia Taylor
;; Version: 0.2.0
;; Package-Requires: ((emacs "28.1") (consult "0.35") (marginalia "0.15") (mcp "0.1"))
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
(require 'mcp)

(defun ccc--server-name (root)
  "Return the mcp.el server name for ROOT, unique per full path."
  (let ((dir (directory-file-name root)))
    (format "cocoindex-code:%s-%s"
            (file-name-nondirectory dir)
            (substring (secure-hash 'md5 dir) 0 8))))

(defun ccc--ensure-server (root)
  "Ensure an MCP server is running for ROOT, starting one if needed."
  (let ((name (ccc--server-name root)))
    (unless (mcp--server-running-p name)
      (mcp-connect-server name
                          :command "docker"
                          :args (list "exec" "-i"
                                      "-e" (concat "COCOINDEX_CODE_HOST_CWD=" root)
                                      "cocoindex-code" "ccc" "mcp")
                          :syncp t))
    (gethash name mcp-server-connections)))

(define-fringe-bitmap 'ccc-range-bar
  (make-vector 40 #b00111000) nil nil '(top periodic))

(defcustom ccc-project-root nil
  "Root directory for ccc commands. Defaults to project root or `default-directory'.")

(defvar ccc-search-history nil)
(defvar ccc-search-results-limit 10)
(defvar ccc-path-filter nil)
(defvar ccc--current-candidates nil)

(defun ccc--mcp-results-to-plists (mcp-response)
  "Convert mcp-call-tool response to list of result plists."
  (let* ((text     (plist-get (aref (plist-get mcp-response :content) 0) :text))
         (parsed   (json-parse-string text :object-type 'hash-table :array-type 'list))
         (results  (gethash "results" parsed)))
    (mapcar (lambda (r)
              (list :score    (gethash "score"      r)
                    :file     (gethash "file_path"  r)
                    :start    (gethash "start_line" r)
                    :end      (gethash "end_line"   r)
                    :language (gethash "language"   r)
                    :body     (gethash "content"    r)))
            results)))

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
         (server  (ccc--ensure-server root))
         (response (mcp-call-tool server "search"
                                  (list :query query
                                        :limit ccc-search-results-limit
                                        :paths ccc-path-filter
                                        :refresh_index :json-false)))
         (results (ccc--mcp-results-to-plists response)))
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

(defun ccc-index ()
  "Trigger a cocoindex-code index refresh for the current project.
Blocks until indexing completes."
  (interactive)
  (let* ((root   (or ccc-project-root
                     (when-let (pr (project-current nil))
                       (project-root pr))
                     default-directory))
         (server (ccc--ensure-server root)))
    (message "ccc: indexing %s..." root)
    (mcp-call-tool server "search"
                   (list :query "" :limit 1 :refresh_index t))
    (message "ccc: indexing complete.")))

(provide 'ccc)

;;; ccc.el ends here
