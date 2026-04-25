;;; ccc.el --- Semantic code search via cocoindex-code -*- lexical-binding: t; -*-
;;
;; Author: Olivia Taylor
;; Version: 0.2.0
;; Package-Requires: ((emacs "28.1") (project "0.10.0") (consult "0.35") (marginalia "0.15") (mcp "0.1"))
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
(require 'project)

(define-fringe-bitmap 'ccc-range-bar
  (make-vector 40 #b00111000) nil nil '(top periodic))

(defvar ccc-search-history nil)
(defcustom ccc-docker-container-name "cocoindex-code"
  "Name of the Docker container to use when `ccc-use-docker' is non-nil."
  :type 'string
  :group 'ccc)
(defcustom ccc-cli-command-name "ccc"
  "Name of the CLI command to use for `ccc'."
  :type 'string
  :group 'ccc)
(defcustom ccc-use-docker 't
  "If non-nil, run `ccc' with `docker exec'. Otherwise use `ccc' from PATH.
The docker container name will be selected with `ccc-docker-container-name'"
  :type 'boolean
  :group 'ccc)
(defcustom ccc-default-search-results-limit 10
  "Default maximum number of search results."
  :type 'integer
  :group 'ccc)
(defcustom ccc-default-path-filter '()
  "List of path prefixes to limit search results, or empty list for no filtering."
  :type '(repeat string)
  :group 'ccc)
(defcustom ccc-file-name-length-limit 80
  "Maximum length for displayed file paths in search results."
  :type 'integer
  :group 'ccc)
(defvar ccc--current-candidates nil)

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
                          :command (if ccc-use-docker "docker" ccc-cli-command-name)
                          :args (if ccc-use-docker
                                    (list "exec" "-i"
                                          "-e" (concat "COCOINDEX_CODE_HOST_CWD=" root)
                                          ccc-docker-container-name ccc-cli-command-name "mcp")
                                  (list "mcp"))
                          :syncp t))
    (gethash name mcp-server-connections)))

(defun ccc--mcp-results-to-plists (mcp-response)
  "Convert mcp-call-tool response in MCP-RESPONSE to list of result plists."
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
  "Annotate a search CANDIDATE from a ccc query for use with `marginalia'."
  (when-let (r (cdr (assoc candidate ccc--current-candidates)))
    (marginalia--fields
     ((format "lines %d-%d" (plist-get r :start) (plist-get r :end))
      :face 'marginalia-number)
     ((plist-get r :language)
      :face 'marginalia-type)
     ((format "score %.3f" (plist-get r :score))
      :face 'marginalia-documentation))))

(defun ccc--file-name-trim (file-path limit)
  "Trim FILE-PATH to fit within LIMIT characters, keeping the end of the path."
  (let* ((len (length file-path))
         (trimmed (if (> len limit)
                      (concat "..." (string-limit file-path (- limit 3) 't))
                    file-path)))
    trimmed))

(defun ccc--create-candidate (search-result)
  "Create a completion candidate string from a SEARCH-RESULT plist."
  (let ((key (format "%s:%d" (ccc--file-name-trim (plist-get search-result :file) ccc-file-name-length-limit) (plist-get search-result :start))))
    (cons key search-result)))

(defun ccc-search (query &optional ccc-project-root ccc-search-results-limit ccc-path-filter)
  "Semantic code search for QUERY and select result with completion.
Use CCC-PROJECT-ROOT to override the project root from `project-current'.
Use CCC-SEARCH-RESULTS-LIMIT to override the number of search results
from `ccc-search-results-limit'.
Use CCC-PATH-FILTER to override the path filter from `ccc-default-path-filter'."
  (interactive "sSearch query: ")
  (let* ((root (or ccc-project-root
                   (when-let (pr (project-current nil))
                     (project-root pr))
                   default-directory))
         (search-results-limit (or ccc-search-results-limit ccc-default-search-results-limit))
         (path-filter (or ccc-path-filter ccc-default-path-filter))
         (valid-path-filter (if (listp path-filter) (vconcat path-filter) (error "Invalid path filter: %s" path-filter)))
         (server  (ccc--ensure-server root))
         (response (mcp-call-tool server "search"
                                  (list :query query
                                        :limit search-results-limit
                                        :paths valid-path-filter
                                        :refresh_index :json-false)))
         (results (ccc--mcp-results-to-plists response)))
    (if (null results)
        (message "No results for: %s" query)
      (let* ((sorted (seq-sort-by (lambda (r) (plist-get r :score)) #'> results))
             (candidates (mapcar #'ccc--create-candidate sorted))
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

(defun ccc-index (&optional ccc-project-root)
  "Trigger a cocoindex-code index refresh for the current project.
Use CCC-PROJECT-ROOT to override the project root.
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

(add-to-list 'marginalia-annotators
             '(ccc-result ccc--annotate builtin none))

(provide 'ccc)

;;; ccc.el ends here
