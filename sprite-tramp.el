;;; sprite-tramp.el --- TRAMP integration for Sprites -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Thomas Ptacek

;; Author: Thomas Ptacek <thomas@sockpuppet.org>
;; Maintainer: Thomas Ptacek <thomas@sockpuppet.org>
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1"))
;; Keywords: files, tools, convenience
;; URL: https://github.com/tqbf/sprite-tramp

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; sprite-tramp provides TRAMP integration for Sprites (sprites.dev),
;; enabling seamless file access and editing within Sprite VMs using
;; the Sprites REST API rather than SSH.
;;
;; Usage:
;;   M-x sprite-list-sprites   - List all sprites across all orgs
;;   (future) Open files with: sprite:<name>:/path/to/file
;;
;; Configuration:
;;   API tokens are retrieved automatically using the `sprite` CLI tool.

;;; Code:

(require 'tramp)
(require 'sprite-api)

;;; ============================================================
;;; TRAMP Method Registration
;;; ============================================================

(defconst sprite-tramp-method "sprite"
  "TRAMP method name for Sprite access.")

;; Register the sprite method with TRAMP.
;; We don't set login-program or remote-shell because we handle everything
;; via HTTP API, not SSH.  We deliberately omit tramp-remote-shell to avoid
;; TRAMP treating this as an SSH-like method.
;; We include %h in login-args to satisfy TRAMP's hostname validation check.
(add-to-list 'tramp-methods
             `(,sprite-tramp-method
               (tramp-login-program nil)
               (tramp-login-args (("%h")))))

;; Advise tramp-sh-file-name-handler-p to return nil for sprite method.
;; This prevents TRAMP from treating sprite as an SSH-like method that
;; requires multi-hop hostname validation.
(defun sprite-tramp--not-sh-handler-p (orig-fun vec)
  "Advice for `tramp-sh-file-name-handler-p' to exclude sprite method.
ORIG-FUN is the original function, VEC is the TRAMP file name vector."
  (and vec
       (ignore-errors (tramp-file-name-method vec))
       (not (string= (tramp-file-name-method vec) sprite-tramp-method))
       (funcall orig-fun vec)))

(with-eval-after-load 'tramp-sh
  (advice-add 'tramp-sh-file-name-handler-p :around #'sprite-tramp--not-sh-handler-p))

;;; ============================================================
;;; Filename Handler (sprite:<name>:/path → /sprite:<name>:/path)
;;; ============================================================

(defconst sprite-tramp-file-name-regexp
  "\\`sprite:\\([^:]+\\):\\(/.*\\)\\'"
  "Regexp matching user-facing sprite file names.
Group 1 is the sprite name, group 2 is the absolute path.")

(defun sprite-tramp-rewrite-handler (operation &rest args)
  "Handle file operations for sprite: prefix filenames.
Rewrites sprite:<name>:/path to /sprite:<name>:/path and delegates to TRAMP.
OPERATION is the file operation, ARGS are its arguments."
  (let ((filename (car args)))
    (cond
     ;; Direct match: sprite:name:/path
     ((and (stringp filename)
           (string-match sprite-tramp-file-name-regexp filename))
      (let* ((sprite-name (match-string 1 filename))
             (path (match-string 2 filename))
             (tramp-filename (format "/sprite:%s:%s" sprite-name path))
             (file-name-handler-alist
              (rassq-delete-all 'sprite-tramp-rewrite-handler
                                (copy-alist file-name-handler-alist))))
        (apply operation tramp-filename (cdr args))))

     ;; Special handling for expand-file-name to catch sprite: before expansion
     ((and (eq operation 'expand-file-name)
           (stringp filename)
           (string-match "\\`sprite:\\([^:]+\\):\\(/.*\\)\\'" filename))
      ;; Return the properly formatted TRAMP path without expanding
      (format "/sprite:%s:%s" (match-string 1 filename) (match-string 2 filename)))

     ;; Not our format, pass through
     (t
      (let ((file-name-handler-alist
             (rassq-delete-all 'sprite-tramp-rewrite-handler
                               (copy-alist file-name-handler-alist))))
        (apply operation args))))))

;;;###autoload
(defun sprite-tramp-register-file-name-handler ()
  "Register the sprite: filename handler.
This must be called before TRAMP's handler to intercept sprite: prefixes."
  (add-to-list 'file-name-handler-alist
               (cons sprite-tramp-file-name-regexp
                     #'sprite-tramp-rewrite-handler)))

;; Auto-register on load
;;;###autoload
(sprite-tramp-register-file-name-handler)

;;; ============================================================
;;; TRAMP Foreign File Name Handler
;;; ============================================================

;; Predicate: check if this is a sprite method file
(defun sprite-tramp-file-name-p (vec-or-filename)
  "Check if VEC-OR-FILENAME is for the sprite method."
  (ignore-errors
    (let* ((vec (cond
                 ((tramp-file-name-p vec-or-filename) vec-or-filename)
                 ((stringp vec-or-filename)
                  (tramp-dissect-file-name vec-or-filename))
                 (t nil))))
      (and vec
           (string= (tramp-file-name-method vec) sprite-tramp-method)))))

;; Handler alist: maps file operations to our handlers
;; We use tramp-handle-* for things TRAMP can do generically,
;; and sprite-tramp-handle-* for sprite-specific operations
(defconst sprite-tramp-file-name-handler-alist
  '((access-file . sprite-tramp-handle-access-file)
    (add-name-to-file . ignore)
    (copy-directory . tramp-handle-copy-directory)
    (copy-file . sprite-tramp-handle-copy-file)
    (delete-directory . sprite-tramp-handle-delete-directory)
    (delete-file . sprite-tramp-handle-delete-file)
    (directory-file-name . tramp-handle-directory-file-name)
    (directory-files . sprite-tramp-handle-directory-files)
    (directory-files-and-attributes . sprite-tramp-handle-directory-files-and-attributes)
    (dired-compress-file . ignore)
    (dired-uncache . sprite-tramp-handle-dired-uncache)
    (expand-file-name . sprite-tramp-handle-expand-file-name)
    (file-accessible-directory-p . sprite-tramp-handle-file-accessible-directory-p)
    (file-acl . ignore)
    (file-attributes . sprite-tramp-handle-file-attributes)
    (file-directory-p . sprite-tramp-handle-file-directory-p)
    (file-equal-p . tramp-handle-file-equal-p)
    (file-executable-p . sprite-tramp-handle-file-executable-p)
    (file-exists-p . sprite-tramp-handle-file-exists-p)
    (file-in-directory-p . tramp-handle-file-in-directory-p)
    (file-local-copy . sprite-tramp-handle-file-local-copy)
    (file-locked-p . tramp-handle-file-locked-p)
    (file-modes . sprite-tramp-handle-file-modes)
    (file-name-all-completions . sprite-tramp-handle-file-name-all-completions)
    (file-name-as-directory . tramp-handle-file-name-as-directory)
    (file-name-case-insensitive-p . tramp-handle-file-name-case-insensitive-p)
    (file-name-completion . tramp-handle-file-name-completion)
    (file-name-directory . tramp-handle-file-name-directory)
    (file-name-nondirectory . tramp-handle-file-name-nondirectory)
    (file-newer-than-file-p . sprite-tramp-handle-file-newer-than-file-p)
    (file-notify-add-watch . ignore)
    (file-notify-rm-watch . ignore)
    (file-notify-valid-p . ignore)
    (file-ownership-preserved-p . ignore)
    (file-readable-p . sprite-tramp-handle-file-readable-p)
    (file-regular-p . tramp-handle-file-regular-p)
    (file-remote-p . tramp-handle-file-remote-p)
    (file-selinux-context . ignore)
    (file-symlink-p . sprite-tramp-handle-file-symlink-p)
    (file-system-info . ignore)
    (file-truename . sprite-tramp-handle-file-truename)
    (file-writable-p . sprite-tramp-handle-file-writable-p)
    (find-backup-file-name . sprite-tramp-handle-find-backup-file-name)
    (insert-directory . sprite-tramp-handle-insert-directory)
    (insert-file-contents . sprite-tramp-handle-insert-file-contents)
    (list-system-processes . ignore)
    (load . tramp-handle-load)
    (lock-file . ignore)
    (make-auto-save-file-name . sprite-tramp-handle-make-auto-save-file-name)
    (make-directory . sprite-tramp-handle-make-directory)
    (make-nearby-temp-file . tramp-handle-make-nearby-temp-file)
    (make-process . ignore)
    (make-symbolic-link . ignore)
    (process-file . sprite-tramp-handle-process-file)
    (rename-file . sprite-tramp-handle-rename-file)
    (set-file-acl . ignore)
    (set-file-modes . sprite-tramp-handle-set-file-modes)
    (set-file-selinux-context . ignore)
    (set-file-times . ignore)
    (set-visited-file-modtime . sprite-tramp-handle-set-visited-file-modtime)
    (shell-command . ignore)
    (start-file-process . ignore)
    (substitute-in-file-name . tramp-handle-substitute-in-file-name)
    (temporary-file-directory . tramp-handle-temporary-file-directory)
    (tramp-get-home-directory . ignore)
    (tramp-get-remote-gid . ignore)
    (tramp-get-remote-groups . ignore)
    (tramp-get-remote-uid . ignore)
    (tramp-set-file-uid-gid . ignore)
    (unhandled-file-name-directory . ignore)
    (unlock-file . ignore)
    (vc-registered . ignore)
    (verify-visited-file-modtime . sprite-tramp-handle-verify-visited-file-modtime)
    (write-region . sprite-tramp-handle-write-region))
  "Alist of handler functions for sprite TRAMP method.")

;; Recursion guard to prevent infinite loops in file operations
(defvar sprite-tramp--in-operation nil
  "Non-nil when we're inside a sprite-tramp operation.
Used to prevent infinite recursion from re-entrant calls.")

;; The main handler dispatcher for TRAMP foreign method
(defun sprite-tramp-file-name-handler (operation &rest args)
  "Invoke the sprite handler for OPERATION with ARGS.
This is the TRAMP foreign file name handler for sprite: method."
  (if-let ((fn (assoc operation sprite-tramp-file-name-handler-alist)))
      (save-match-data (apply (cdr fn) args))
    (tramp-run-real-handler operation args)))

;; Prevent project-try-vc from running on sprite files to avoid recursion
(defun sprite-tramp--project-try-sprite (dir)
  "Return a minimal project for DIR if it's a sprite path.
This prevents project-try-vc from running and causing recursion."
  (when (and (stringp dir) (string-prefix-p "/sprite:" dir))
    ;; Return a transient project so project.el stops looking
    (cons 'transient dir)))

;; Add our project function with high priority to intercept before vc
(with-eval-after-load 'project
  (add-hook 'project-find-functions #'sprite-tramp--project-try-sprite -90))

;; Register with TRAMP's foreign handler system.
;; Must be done before the sh handler fallback is registered.
(tramp-register-foreign-file-name-handler
 #'sprite-tramp-file-name-p #'sprite-tramp-file-name-handler)

;;; ============================================================
;;; TRAMP Hostname Completion (required for completion to work)
;;; ============================================================

(defun sprite-tramp--parse-sprite-names (&optional _ignored)
  "Return a list of sprite names for TRAMP completion.
Returns list of (nil SPRITE-NAME) pairs as TRAMP expects.
_IGNORED is the argument passed by TRAMP (unused)."
  (ignore-errors
    (let ((result nil))
      (dolist (org (ignore-errors (sprite-api-get-orgs)))
        (let ((token (ignore-errors (sprite-api-get-token org))))
          (when token
            (dolist (sprite (ignore-errors (sprite-api-list-sprites org token)))
              (let ((name (alist-get 'name sprite)))
                (when name
                  (push (list nil name) result)))))))
      result)))

;; Register completion function for sprite method
;; This tells TRAMP what hostnames are valid for sprite: method
(tramp-set-completion-function
 sprite-tramp-method
 '((sprite-tramp--parse-sprite-names "")))

;; Ensure our foreign handler is found before the sh fallback.
;; Re-register after tramp-sh loads to ensure we're before the identity fallback.
(with-eval-after-load 'tramp-sh
  (tramp-register-foreign-file-name-handler
   #'sprite-tramp-file-name-p #'sprite-tramp-file-name-handler))

;;; ============================================================
;;; Sprite/Org Resolution and Token Management
;;; ============================================================

(defvar sprite-tramp--sprite-org-cache (make-hash-table :test 'equal)
  "Cache mapping sprite names to their org.")

(defvar sprite-tramp--default-org nil
  "Default org to use for API calls.  Cached on first use.")

(defun sprite-tramp--get-default-org ()
  "Get the default org (first available org)."
  (or sprite-tramp--default-org
      (setq sprite-tramp--default-org (car (sprite-api-get-orgs)))))

(defun sprite-tramp--get-org-for-sprite (sprite-name)
  "Get the org that owns SPRITE-NAME.
For now, uses the default org.  Could be extended to look up sprite ownership."
  (or (gethash sprite-name sprite-tramp--sprite-org-cache)
      (let ((org (sprite-tramp--get-default-org)))
        (puthash sprite-name org sprite-tramp--sprite-org-cache)
        org)))

(defun sprite-tramp--get-token-for-sprite (sprite-name)
  "Get API token for the org that owns SPRITE-NAME."
  (let ((org (sprite-tramp--get-org-for-sprite sprite-name)))
    (when org
      (sprite-api-get-token org))))

;;; ============================================================
;;; Cache for file attributes
;;; ============================================================

(defvar sprite-tramp--attr-cache (make-hash-table :test 'equal)
  "Cache for file attributes.  Key is (sprite . path), value is (time . attrs).")

(defvar sprite-tramp--dir-cache (make-hash-table :test 'equal)
  "Cache for directory listings.  Key is (sprite . path), value is (time . entries).")

(defconst sprite-tramp--attr-cache-ttl 15
  "Attribute cache TTL in seconds.")

(defconst sprite-tramp--dir-cache-ttl 15
  "Directory listing cache TTL in seconds.")

(defun sprite-tramp--cache-key (sprite path)
  "Create cache key for SPRITE and PATH."
  (cons sprite path))

(defun sprite-tramp--cache-get (sprite path)
  "Get cached attributes for PATH on SPRITE, or nil if expired/missing."
  (let ((entry (gethash (sprite-tramp--cache-key sprite path) sprite-tramp--attr-cache)))
    (when entry
      (let ((cached-time (car entry))
            (attrs (cdr entry)))
        (if (< (- (float-time) cached-time) sprite-tramp--attr-cache-ttl)
            attrs
          ;; Expired
          (remhash (sprite-tramp--cache-key sprite path) sprite-tramp--attr-cache)
          nil)))))

(defun sprite-tramp--dir-cache-get (sprite path)
  "Get cached directory listing for PATH on SPRITE, or nil if expired/missing."
  (let ((entry (gethash (sprite-tramp--cache-key sprite path) sprite-tramp--dir-cache)))
    (when entry
      (let ((cached-time (car entry))
            (response (cdr entry)))
        (if (< (- (float-time) cached-time) sprite-tramp--dir-cache-ttl)
            response
          ;; Expired
          (remhash (sprite-tramp--cache-key sprite path) sprite-tramp--dir-cache)
          nil)))))

(defun sprite-tramp--dir-cache-put (sprite path response)
  "Cache directory listing RESPONSE for PATH on SPRITE."
  (puthash (sprite-tramp--cache-key sprite path)
           (cons (float-time) response)
           sprite-tramp--dir-cache)
  response)

(defun sprite-tramp--cache-put (sprite path attrs)
  "Cache ATTRS for PATH on SPRITE."
  (puthash (sprite-tramp--cache-key sprite path)
           (cons (float-time) attrs)
           sprite-tramp--attr-cache)
  attrs)

;;; ============================================================
;;; Convert API response to Emacs file-attributes format
;;; ============================================================

(defun sprite-tramp--entry-to-attributes (entry)
  "Convert API ENTRY to Emacs file-attributes format.
ENTRY is an alist with keys: name, path, type, size, mode, modTime, isDir, linkTarget."
  (let* ((is-dir (eq (alist-get 'isDir entry) t))
         (entry-type (alist-get 'type entry))
         (is-symlink (string= entry-type "symlink"))
         (link-target (alist-get 'linkTarget entry))
         (size (or (alist-get 'size entry) 0))
         (mode-str (or (alist-get 'mode entry) "644"))
         (mode (sprite-api--parse-mode mode-str))
         (mtime (sprite-api--parse-time (alist-get 'modTime entry)))
         ;; Type: t=dir, nil=file, string=symlink target
         (file-type (cond
                     (is-symlink (or link-target "?"))
                     (is-dir t)
                     (t nil))))
    ;; file-attributes format:
    ;; (type links uid gid atime mtime ctime size mode gid-change inode device)
    (list file-type               ; type: t=dir, nil=file, string=symlink target
          1                        ; links
          0                        ; uid
          0                        ; gid
          mtime                    ; atime (use mtime)
          mtime                    ; mtime
          mtime                    ; ctime (use mtime)
          size                     ; size
          mode                     ; mode as integer
          nil                      ; gid-change
          0                        ; inode
          0)))                     ; device

;;; ============================================================
;;; Real File Operation Handlers
;;; ============================================================

(defun sprite-tramp-handle-file-attributes (filename &optional id-format)
  "Return file attributes for FILENAME.
ID-FORMAT specifies the format for uid/gid (ignored for now)."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         ;; Normalize path (remove trailing slash for files)
         (path (if (and (> (length localname) 1)
                        (string-suffix-p "/" localname))
                   (substring localname 0 -1)
                 localname))
         (parent-dir (unless (string= path "/")
                       (file-name-directory (directory-file-name path))))
         (basename (file-name-nondirectory (directory-file-name path))))
    ;; Check attribute cache first
    (let ((cached-attrs (sprite-tramp--cache-get sprite path)))
      (if cached-attrs
          cached-attrs
        ;; Check if parent directory listing is cached
        (let ((cached-dir (and parent-dir
                               (sprite-tramp--dir-cache-get sprite parent-dir))))
          (if cached-dir
              ;; Parent is cached - look up entry or return nil (negative cache)
              (let* ((entries (alist-get 'entries cached-dir))
                     (entry (seq-find (lambda (e) (string= (alist-get 'name e) basename))
                                      entries)))
                (when entry
                  (let ((attrs (sprite-tramp--entry-to-attributes entry)))
                    (sprite-tramp--cache-put sprite path attrs)
                    attrs)))
            ;; Parent not cached - fetch from API
            (let ((token (sprite-tramp--get-token-for-sprite sprite)))
          (when token
            (if (string= path "/")
                ;; Special case for root: synthesize attributes
                (list t 1 0 0 (current-time) (current-time) (current-time)
                      4096 #o755 nil 0 0)
              ;; For other paths, list parent directory and find our entry
              (let ((response (sprite-api-fs-list sprite token (or parent-dir "/"))))
                (when response
                  ;; Cache the parent directory listing
                  (sprite-tramp--dir-cache-put sprite (or parent-dir "/") response)
                  (let* ((entries (alist-get 'entries response))
                         (entry (seq-find (lambda (e) (string= (alist-get 'name e) basename))
                                          entries)))
                    (when entry
                      (let ((attrs (sprite-tramp--entry-to-attributes entry)))
                        (sprite-tramp--cache-put sprite path attrs)
                        attrs))))))))))))))

(defun sprite-tramp-handle-file-exists-p (filename)
  "Check if FILENAME exists on the sprite."
  (not (null (sprite-tramp-handle-file-attributes filename))))

(defun sprite-tramp-handle-access-file (filename string)
  "Check if FILENAME is accessible, signaling an error if not.
STRING is used in the error message."
  (unless (sprite-tramp-handle-file-exists-p filename)
    (signal 'file-missing (list string "No such file or directory" filename))))

(defun sprite-tramp-handle-file-accessible-directory-p (filename)
  "Check if FILENAME is an accessible directory."
  (and (sprite-tramp-handle-file-exists-p filename)
       (sprite-tramp-handle-file-directory-p filename)))

(defun sprite-tramp-handle-dired-uncache (dir)
  "Remove DIR from the sprite cache."
  (let* ((vec (tramp-dissect-file-name dir))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec)))
    (sprite-tramp--invalidate-cache sprite localname)))

(defun sprite-tramp-handle-expand-file-name (name &optional dir)
  "Expand NAME relative to DIR for sprite files."
  ;; Use tramp-run-real-handler to avoid infinite recursion
  (let ((dir (or dir default-directory)))
    (cond
     ;; Handle ~ expansion - just use local home for now
     ((string-prefix-p "~" name)
      (tramp-run-real-handler 'expand-file-name (list name)))
     ;; Absolute sprite path - already expanded
     ((string-match "\\`/sprite:" name)
      name)
     ;; Relative path with sprite dir - combine them
     ((and (stringp dir) (string-match "\\`/sprite:\\([^:]+\\):\\(.*\\)" dir))
      (let ((sprite (match-string 1 dir))
            (base (match-string 2 dir)))
        (format "/sprite:%s:%s"
                sprite
                (expand-file-name name base))))
     ;; Fall back to real handler
     (t (tramp-run-real-handler 'expand-file-name (list name dir))))))

(defun sprite-tramp-handle-file-directory-p (filename)
  "Check if FILENAME is a directory on the sprite."
  (let ((attrs (sprite-tramp-handle-file-attributes filename)))
    (and attrs (eq t (car attrs)))))

(defun sprite-tramp-handle-file-readable-p (filename)
  "Check if FILENAME is readable on the sprite."
  ;; If we can get attributes, assume readable
  (sprite-tramp-handle-file-exists-p filename))

(defun sprite-tramp-handle-file-writable-p (filename)
  "Check if FILENAME is writable on the sprite.
Returns t if the file exists and is writable, or if parent directory exists."
  (let* ((vec (tramp-dissect-file-name filename))
         (localname (tramp-file-name-localname vec)))
    (if (sprite-tramp-handle-file-exists-p filename)
        ;; File exists - check write permission
        (let ((attrs (sprite-tramp-handle-file-attributes filename)))
          (when attrs
            (let ((mode (nth 8 attrs)))
              ;; Check if any write bit is set (owner, group, or other)
              (not (zerop (logand mode #o222))))))
      ;; File doesn't exist - check if parent directory is writable
      (let ((parent (file-name-directory (directory-file-name localname))))
        (when parent
          (sprite-tramp-handle-file-writable-p
           (tramp-make-tramp-file-name vec parent)))))))

(defun sprite-tramp-handle-file-executable-p (filename)
  "Check if FILENAME is executable on the sprite."
  (let ((attrs (sprite-tramp-handle-file-attributes filename)))
    (when attrs
      (let ((mode (nth 8 attrs)))
        ;; Check if any execute bit is set
        (not (zerop (logand mode #o111)))))))

(defun sprite-tramp-handle-file-symlink-p (filename)
  "Check if FILENAME is a symlink on the sprite.
Returns the link target if it's a symlink, nil otherwise."
  (let ((attrs (sprite-tramp-handle-file-attributes filename)))
    (when attrs
      (let ((file-type (car attrs)))
        ;; If file-type is a string, it's a symlink and the string is the target
        (when (stringp file-type)
          file-type)))))

(defun sprite-tramp-handle-file-truename (filename)
  "Return the true name of FILENAME, resolving symlinks.
Uses exec readlink -f for proper resolution."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite)))
    (if (and token (sprite-tramp-handle-file-exists-p filename))
        ;; Use readlink -f to resolve symlinks
        (let ((result (string-trim
                       (sprite-api-exec sprite token
                                        (list "readlink" "-f" localname)))))
          (if (and result (not (string-empty-p result)))
              (format "/sprite:%s:%s" sprite result)
            filename))
      filename)))

(defun sprite-tramp-handle-file-modes (filename &optional flag)
  "Return mode bits of FILENAME as an integer.
FLAG is ignored for now."
  (let ((attrs (sprite-tramp-handle-file-attributes filename)))
    (if attrs
        (nth 8 attrs)
      #o644)))  ; Default if not found

(defun sprite-tramp-handle-directory-files
    (directory &optional full match nosort count)
  "Return a list of names of files in DIRECTORY.
FULL, MATCH, NOSORT, COUNT have standard meanings."
  (let ((entries (sprite-tramp-handle-directory-files-and-attributes
                  directory full match nosort nil count)))
    (mapcar #'car entries)))

(defun sprite-tramp-handle-directory-files-and-attributes
    (directory &optional full match nosort id-format count)
  "List DIRECTORY with attributes.
FULL, MATCH, NOSORT, ID-FORMAT, COUNT have standard meanings."
  (let* ((vec (tramp-dissect-file-name directory))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (result '()))
    (when token
      ;; Check directory cache first
      (let ((response (or (sprite-tramp--dir-cache-get sprite localname)
                          (let ((fresh (sprite-api-fs-list sprite token localname)))
                            (when fresh
                              (sprite-tramp--dir-cache-put sprite localname fresh))
                            fresh))))
        (when response
          (let ((entries (alist-get 'entries response)))
            ;; Add . and .. entries with synthesized directory attributes
            ;; We synthesize these to avoid recursion when project-try-vc walks up trees
            (let ((synth-dir-attrs (list t 1 0 0 (current-time) (current-time) (current-time)
                                         4096 #o755 nil 0 0)))
              (push (cons (if full (concat (file-name-as-directory directory) ".") ".")
                          synth-dir-attrs)
                    result)
              (push (cons (if full (concat (file-name-as-directory directory) "..") "..")
                          synth-dir-attrs)
                    result))
            ;; Add actual entries
            (dolist (entry entries)
              (let* ((name (alist-get 'name entry))
                     (fullname (if full
                                   (concat (file-name-as-directory directory) name)
                                 name))
                     (attrs (sprite-tramp--entry-to-attributes entry)))
                ;; Cache the attributes
                (sprite-tramp--cache-put sprite (alist-get 'path entry) attrs)
                ;; Apply match filter
                (when (or (null match) (string-match-p match name))
                  (push (cons fullname attrs) result))))))))
    ;; Apply count limit
    (when (and count (> (length result) count))
      (setq result (seq-take result count)))
    ;; Sort unless nosort
    (if nosort
        (nreverse result)
      (sort (nreverse result) (lambda (a b) (string< (car a) (car b)))))))

(defun sprite-tramp-handle-file-name-all-completions (filename directory)
  "Return completions for FILENAME in DIRECTORY."
  (let* ((vec (tramp-dissect-file-name directory))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (result '()))
    (when token
      ;; Use cached directory listing if available
      (let ((response (or (sprite-tramp--dir-cache-get sprite localname)
                          (let ((fresh (sprite-api-fs-list sprite token localname)))
                            (when fresh
                              (sprite-tramp--dir-cache-put sprite localname fresh))
                            fresh))))
        (when response
          (dolist (entry (alist-get 'entries response))
            (let ((name (alist-get 'name entry))
                  (is-dir (eq (alist-get 'isDir entry) t)))
              (when (string-prefix-p filename name)
                (push (if is-dir (concat name "/") name) result)))))))
    (nreverse result)))

(defun sprite-tramp-handle-make-auto-save-file-name ()
  "Return a file name for auto-saving the current buffer.
Uses local temp directory to avoid prompts."
  (let ((buffer-file-name (buffer-file-name)))
    (when buffer-file-name
      (let* ((vec (tramp-dissect-file-name buffer-file-name))
             (sprite (tramp-file-name-host vec))
             (localname (tramp-file-name-localname vec))
             ;; Create a unique local filename based on sprite and path
             (hash (md5 (format "%s:%s" sprite localname)))
             (base (file-name-nondirectory localname))
             (auto-save-name (format "#%s-%s#" base (substring hash 0 8))))
        (expand-file-name auto-save-name temporary-file-directory)))))

(defun sprite-tramp-handle-find-backup-file-name (filename)
  "Find backup file name for FILENAME.
Uses local temp directory to store backups."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (hash (md5 (format "%s:%s" sprite localname)))
         (base (file-name-nondirectory localname))
         (backup-name (format "%s~%s~" base (substring hash 0 8))))
    (list (expand-file-name backup-name temporary-file-directory))))

(defun sprite-tramp-handle-file-newer-than-file-p (file1 file2)
  "Return t if FILE1 is newer than FILE2.
If either file doesn't exist, return nil.
Handles mixed local/remote file comparisons."
  (let* ((attrs1 (if (tramp-tramp-file-p file1)
                     (sprite-tramp-handle-file-attributes file1)
                   (file-attributes file1)))
         (attrs2 (if (tramp-tramp-file-p file2)
                     (sprite-tramp-handle-file-attributes file2)
                   (file-attributes file2)))
         (time1 (and attrs1 (nth 5 attrs1)))
         (time2 (and attrs2 (nth 5 attrs2))))
    (and time1 time2 (time-less-p time2 time1))))

(defun sprite-tramp-handle-set-visited-file-modtime (&optional time-list)
  "Set visited file modtime.
TIME-LIST is the modification time to set, or nil to use file's mtime."
  (unless (buffer-file-name)
    (error "No visited file"))
  (unless time-list
    (let ((attrs (sprite-tramp-handle-file-attributes (buffer-file-name))))
      (setq time-list (and attrs (nth 5 attrs)))))
  (when time-list
    (set-visited-file-modtime time-list)))

(defun sprite-tramp-handle-verify-visited-file-modtime (&optional buf)
  "Check if BUF's visited file has been modified on disk.
Returns t if the file hasn't changed, nil if it has."
  (with-current-buffer (or buf (current-buffer))
    (let* ((filename (buffer-file-name))
           (attrs (and filename (sprite-tramp-handle-file-attributes filename)))
           (mtime (and attrs (nth 5 attrs)))
           (visited-mtime (visited-file-modtime)))
      (or (not filename)
          (not attrs)
          (not mtime)
          (equal mtime visited-mtime)
          ;; Within 1 second is close enough
          (< (abs (float-time (time-subtract mtime visited-mtime))) 1)))))

(defun sprite-tramp-handle-file-local-copy (filename)
  "Create a local copy of FILENAME.
Returns the local filename."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (temp (make-temp-file "sprite-" nil
                               (file-name-extension localname t))))
    (when token
      (let ((content (sprite-api-fs-read sprite token localname)))
        (with-temp-file temp
          (set-buffer-multibyte nil)
          (insert content))))
    temp))

(defun sprite-tramp-handle-insert-file-contents
    (filename &optional visit beg end replace)
  "Insert contents of FILENAME into current buffer.
VISIT, BEG, END, REPLACE have standard meanings."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (content nil)
         (size 0))
    (when token
      ;; Try to read file, handle missing files gracefully
      ;; We use condition-case with inhibit-quit to prevent TRAMP's signal hook
      ;; from interfering with our error handling
      (let ((inhibit-quit nil))
        (condition-case err
            (progn
              (setq content (sprite-api-fs-read sprite token localname))
              (setq size (length content)))
          (file-missing
           ;; File doesn't exist - this is OK for new file creation
           (setq content nil size 0))
          (file-error
           ;; Check if it's a 404 error (file not found)
           ;; Error format can be:
           ;;   ("Reading file" "404" "/path")
           ;;   ("Sprite API error" "open /path: no such file..." "/path")
           (let* ((err-data (cdr err))
                  (err-string (format "%S" err-data))
                  (is-404 (string-match-p "404\\|not found\\|no such file" err-string)))
             (if is-404
                 ;; Treat 404 as missing file - don't re-signal
                 (setq content nil size 0)
               ;; Re-signal other file errors
               (signal (car err) (cdr err))))))))
    (when replace
      (delete-region (point-min) (point-max)))
    ;; Insert content if we have any
    (when content
      ;; Handle partial reads
      (when (or beg end)
        (setq content (substring content (or beg 0) end)))
      (insert content))
    ;; Always set buffer-file-name when visiting
    (when visit
      (setq buffer-file-name filename)
      (setq buffer-read-only nil)
      (set-visited-file-modtime)
      (set-buffer-modified-p nil))
    (list filename size)))

(defun sprite-tramp-handle-insert-directory
    (filename switches &optional wildcard full-directory-p)
  "Insert directory listing for FILENAME.
SWITCHES, WILDCARD, FULL-DIRECTORY-P have standard meanings."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite)))
    (when token
      ;; Use cached directory listing if available
      (let ((response (or (sprite-tramp--dir-cache-get sprite localname)
                          (let ((fresh (sprite-api-fs-list sprite token localname)))
                            (when fresh
                              (sprite-tramp--dir-cache-put sprite localname fresh))
                            fresh))))
        (when response
          (let ((entries (alist-get 'entries response))
                (total-blocks 0))
            ;; Calculate total blocks (rough estimate)
            (dolist (entry entries)
              (cl-incf total-blocks (/ (+ (or (alist-get 'size entry) 0) 511) 512)))
            (insert (format "total %d\n" total-blocks))
            ;; Add . and ..
            (insert "drwxr-xr-x  2 root root 4096 Jan  1 00:00 .\n")
            (insert "drwxr-xr-x  2 root root 4096 Jan  1 00:00 ..\n")
            ;; Add entries
            (dolist (entry entries)
              (let* ((name (alist-get 'name entry))
                     (is-dir (eq (alist-get 'isDir entry) t))
                     (entry-type (alist-get 'type entry))
                     (is-symlink (string= entry-type "symlink"))
                     (link-target (alist-get 'linkTarget entry))
                     (size (or (alist-get 'size entry) 0))
                     (mode-str (or (alist-get 'mode entry) "644"))
                     (mode (sprite-api--parse-mode mode-str))
                     (mtime (sprite-api--parse-time (alist-get 'modTime entry)))
                     (time-str (format-time-string "%b %e %H:%M" mtime))
                     (display-name (if (and is-symlink link-target)
                                       (format "%s -> %s" name link-target)
                                     name)))
                (insert (format "%s  1 root root %8d %s %s\n"
                                (sprite-tramp--mode-to-string mode is-dir is-symlink)
                                size
                                time-str
                                display-name))))))))))

(defun sprite-tramp--mode-to-string (mode is-dir &optional is-symlink)
  "Convert MODE integer to ls-style mode string.
IS-DIR indicates if this is a directory.
IS-SYMLINK indicates if this is a symbolic link."
  (let ((type (cond (is-symlink "l")
                    (is-dir "d")
                    (t "-")))
        (ur (if (> (logand mode #o400) 0) "r" "-"))
        (uw (if (> (logand mode #o200) 0) "w" "-"))
        (ux (if (> (logand mode #o100) 0) "x" "-"))
        (gr (if (> (logand mode #o040) 0) "r" "-"))
        (gw (if (> (logand mode #o020) 0) "w" "-"))
        (gx (if (> (logand mode #o010) 0) "x" "-"))
        (or (if (> (logand mode #o004) 0) "r" "-"))
        (ow (if (> (logand mode #o002) 0) "w" "-"))
        (ox (if (> (logand mode #o001) 0) "x" "-")))
    (concat type ur uw ux gr gw gx or ow ox)))

;;; ============================================================
;;; Cache Invalidation
;;; ============================================================

(defun sprite-tramp--invalidate-cache (sprite path)
  "Invalidate cache for PATH on SPRITE and its parent directory."
  ;; Clear attribute cache
  (remhash (sprite-tramp--cache-key sprite path) sprite-tramp--attr-cache)
  ;; Clear directory cache for the path itself (if it's a directory)
  (remhash (sprite-tramp--cache-key sprite path) sprite-tramp--dir-cache)
  ;; Also invalidate parent directory caches
  (let ((parent (file-name-directory (directory-file-name path))))
    (when parent
      (remhash (sprite-tramp--cache-key sprite parent) sprite-tramp--attr-cache)
      (remhash (sprite-tramp--cache-key sprite parent) sprite-tramp--dir-cache))))

(defun sprite-tramp-clear-caches ()
  "Clear all sprite-tramp caches.
Useful for debugging or forcing fresh data."
  (interactive)
  (clrhash sprite-tramp--attr-cache)
  (clrhash sprite-tramp--dir-cache)
  (message "Sprite-tramp caches cleared"))

;;; ============================================================
;;; Write Operations
;;; ============================================================

(defun sprite-tramp-handle-write-region
    (start end filename &optional append visit lockname mustbenew)
  "Write region from START to END to FILENAME.
APPEND if non-nil means append to existing file contents.
VISIT if non-nil means set this file as visited file.
LOCKNAME is ignored (no locking support).
MUSTBENEW if non-nil signals error if file already exists."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (coding-system-for-write 'raw-text-unix)
         content)
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    ;; Handle mustbenew
    (when (and mustbenew (sprite-tramp-handle-file-exists-p filename))
      (if (eq mustbenew 'excl)
          (signal 'file-already-exists (list "File exists" filename))
        (unless (yes-or-no-p (format "File %s exists; overwrite? " filename))
          (signal 'file-already-exists (list "File exists" filename)))))
    ;; Get content to write
    (setq content
          (if (and (integerp start) (integerp end))
              (encode-coding-string
               (buffer-substring-no-properties start end)
               'utf-8)
            ;; START could be a string (content to write)
            (if (stringp start)
                (encode-coding-string start 'utf-8)
              (encode-coding-string
               (buffer-substring-no-properties (point-min) (point-max))
               'utf-8))))
    ;; Handle append mode
    (when append
      (condition-case nil
          (let ((existing (sprite-api-fs-read sprite token localname)))
            (when existing
              (setq content (concat existing content))))
        (file-missing nil)))  ; File doesn't exist yet, that's OK
    ;; Write the file, creating parent dirs if needed
    (sprite-api-fs-write sprite token localname content nil t)
    ;; Invalidate cache
    (sprite-tramp--invalidate-cache sprite localname)
    ;; Handle visit semantics
    (when (or (eq visit t) (stringp visit))
      (setq buffer-file-name (if (stringp visit) visit filename))
      (set-visited-file-modtime)
      (set-buffer-modified-p nil))
    (when (stringp visit)
      (message "Wrote %s" visit))
    (when (eq visit t)
      (message "Wrote %s" filename))
    ;; Return nil as per Emacs convention
    nil))

(defun sprite-tramp-handle-make-directory (dir &optional parents)
  "Create directory DIR on the sprite.
PARENTS if non-nil means create parent directories as needed."
  (let* ((vec (tramp-dissect-file-name dir))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite)))
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    ;; Check if directory already exists
    (when (sprite-tramp-handle-file-exists-p dir)
      (signal 'file-already-exists (list "File exists" dir)))
    ;; Use exec mkdir to create the directory
    (let* ((mkdir-cmd (if parents
                          (list "mkdir" "-p" localname)
                        (list "mkdir" localname)))
           (result (sprite-api-exec sprite token mkdir-cmd)))
      ;; mkdir returns empty on success
      (when (and result (string-match-p "\\S-" result))
        ;; Non-empty output likely means error
        (unless (string-match-p "File exists" result)
          (signal 'file-error (list "Cannot create directory" dir result)))))
    ;; Invalidate cache
    (sprite-tramp--invalidate-cache sprite localname)))

(defun sprite-tramp-handle-delete-file (filename &optional trash)
  "Delete FILENAME from the sprite.
TRASH is ignored (no trash support)."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite)))
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    (sprite-api-fs-delete sprite token localname nil)
    ;; Invalidate cache
    (sprite-tramp--invalidate-cache sprite localname)))

(defun sprite-tramp-handle-delete-directory (directory &optional recursive trash)
  "Delete DIRECTORY from the sprite.
RECURSIVE if non-nil means delete contents recursively.
TRASH is ignored (no trash support)."
  (let* ((vec (tramp-dissect-file-name directory))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite)))
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    (sprite-api-fs-delete sprite token localname recursive)
    ;; Invalidate cache
    (sprite-tramp--invalidate-cache sprite localname)))

(defun sprite-tramp-handle-rename-file (filename newname &optional ok-if-already-exists)
  "Rename FILENAME to NEWNAME on the sprite.
OK-IF-ALREADY-EXISTS if nil signals error if NEWNAME exists."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (newvec (tramp-dissect-file-name newname))
         (newlocalname (tramp-file-name-localname newvec))
         (token (sprite-tramp--get-token-for-sprite sprite)))
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    ;; Verify both files are on same sprite
    (unless (string= sprite (tramp-file-name-host newvec))
      (signal 'file-error (list "Cannot rename across sprites" filename newname)))
    ;; Check if target exists
    (when (and (not ok-if-already-exists)
               (sprite-tramp-handle-file-exists-p newname))
      (signal 'file-already-exists (list "File exists" newname)))
    ;; Perform rename
    (sprite-api-fs-rename sprite token localname newlocalname)
    ;; Invalidate caches for both paths
    (sprite-tramp--invalidate-cache sprite localname)
    (sprite-tramp--invalidate-cache sprite newlocalname)))

(defun sprite-tramp-handle-copy-file
    (filename newname &optional ok-if-already-exists keep-time
              preserve-uid-gid preserve-extended-attributes)
  "Copy FILENAME to NEWNAME on the sprite.
OK-IF-ALREADY-EXISTS if nil signals error if NEWNAME exists.
KEEP-TIME if non-nil preserves modification time.
PRESERVE-UID-GID and PRESERVE-EXTENDED-ATTRIBUTES control attribute preservation."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (newvec (tramp-dissect-file-name newname))
         (newlocalname (tramp-file-name-localname newvec)))
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    ;; Check if copying to/from same sprite
    (if (and (tramp-tramp-file-p newname)
             (string= sprite (tramp-file-name-host newvec)))
        ;; Same sprite: use API copy
        (progn
          (when (and (not ok-if-already-exists)
                     (sprite-tramp-handle-file-exists-p newname))
            (signal 'file-already-exists (list "File exists" newname)))
          (sprite-api-fs-copy sprite token localname newlocalname
                              nil (or keep-time preserve-uid-gid))
          (sprite-tramp--invalidate-cache sprite newlocalname))
      ;; Different sprite or local: read then write
      (let ((content (sprite-api-fs-read sprite token localname)))
        (if (tramp-tramp-file-p newname)
            ;; Remote destination
            (let* ((new-token (sprite-tramp--get-token-for-sprite
                               (tramp-file-name-host newvec))))
              (when (and (not ok-if-already-exists)
                         (sprite-tramp-handle-file-exists-p newname))
                (signal 'file-already-exists (list "File exists" newname)))
              (sprite-api-fs-write (tramp-file-name-host newvec)
                                   new-token newlocalname content nil t)
              (sprite-tramp--invalidate-cache (tramp-file-name-host newvec) newlocalname))
          ;; Local destination
          (when (and (not ok-if-already-exists) (file-exists-p newname))
            (signal 'file-already-exists (list "File exists" newname)))
          (with-temp-file newname
            (set-buffer-multibyte nil)
            (insert content)))))))

(defun sprite-tramp-handle-set-file-modes (filename mode &optional flag)
  "Set file modes of FILENAME to MODE.
FLAG is ignored."
  (let* ((vec (tramp-dissect-file-name filename))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (mode-str (format "%o" mode)))
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    (sprite-api-fs-chmod sprite token localname mode-str nil)
    ;; Invalidate cache
    (sprite-tramp--invalidate-cache sprite localname)))

(defun sprite-tramp-handle-process-file
    (program &optional infile buffer display &rest args)
  "Run PROGRAM with ARGS on the sprite, with input from INFILE.
Output goes to BUFFER.  DISPLAY is ignored.
Returns exit code (always 0 for now, since exec API doesn't return exit codes)."
  (let* ((vec (tramp-dissect-file-name default-directory))
         (sprite (tramp-file-name-host vec))
         (localname (tramp-file-name-localname vec))
         (token (sprite-tramp--get-token-for-sprite sprite))
         (stdin nil))
    (unless token
      (signal 'file-error (list "Cannot get token for sprite" sprite)))
    ;; Read stdin from INFILE if specified
    (when infile
      (if (tramp-tramp-file-p infile)
          ;; Remote file
          (setq stdin (sprite-api-fs-read sprite token
                                          (tramp-file-name-localname
                                           (tramp-dissect-file-name infile))))
        ;; Local file
        (with-temp-buffer
          (insert-file-contents infile)
          (setq stdin (buffer-string)))))
    ;; Execute command
    (let* ((cmd (cons program args))
           (output (sprite-api-exec sprite token cmd stdin localname)))
      ;; Handle BUFFER argument
      (cond
       ((bufferp buffer)
        (with-current-buffer buffer
          (insert output)))
       ((and (consp buffer) (bufferp (car buffer)))
        ;; (BUFFER STDERR-FILE)
        (with-current-buffer (car buffer)
          (insert output)))
       ((eq buffer t)
        (insert output))
       ((stringp buffer)
        (with-current-buffer (get-buffer-create buffer)
          (insert output))))
      ;; Return exit code (always 0 for now)
      0)))

(defgroup sprite-tramp nil
  "TRAMP integration for Sprites."
  :group 'files
  :group 'tools
  :prefix "sprite-")

(defcustom sprite-cli-command "sprite"
  "Command to invoke the sprite CLI."
  :type 'string
  :group 'sprite-tramp)

;;;###autoload
(defun sprite-list-sprites ()
  "List all sprites across all configured orgs.
Displays sprites in a dedicated buffer with their name, status, and URL."
  (interactive)
  (let ((orgs (sprite-api-get-orgs)))
    (if (null orgs)
        (message "No orgs found. Make sure the sprite CLI is configured.")
      (let ((buffer (get-buffer-create "*Sprites*")))
        (with-current-buffer buffer
          (setq buffer-read-only nil)
          (erase-buffer)
          (insert "Sprites\n")
          (insert (make-string 70 ?=))
          (insert "\n\n")
          (dolist (org orgs)
            (let* ((token (sprite-api-get-token org))
                   (sprites (when token (sprite-api-list-sprites org token))))
              (insert (format "Org: %s\n" org))
              (insert (make-string 70 ?-))
              (insert "\n")
              (if sprites
                  (dolist (sprite sprites)
                    (let ((name (alist-get 'name sprite))
                          (status (alist-get 'status sprite))
                          (url (alist-get 'url sprite)))
                      (insert (format "  %-20s %-10s %s\n" name status url))))
                (insert "  (no sprites or unable to fetch)\n"))
              (insert "\n")))
          (goto-char (point-min))
          (setq buffer-read-only t))
        (switch-to-buffer buffer)))))

(provide 'sprite-tramp)
;;; sprite-tramp.el ends here
