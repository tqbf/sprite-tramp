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

(require 'sprite-api)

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
