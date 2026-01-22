# Slop TRAMP Mode For Sprites

Remotely edit files on a Fly.io Sprite(tm) brand ballpoint disposable computer.

This uses the Sprites FS API, rather than a continuous remote shell connection 
(though we can also exec if we need to).

It sort of works, but I haven't seriously tested it. To try it out:

```bash
emacs -nw \                                                                          [±main ●]
  --eval '(add-to-list '\''load-path "/home/tqbf/codebase/sprite-tramp")' \
  --eval '(require '\''sprite-tramp)'
```


