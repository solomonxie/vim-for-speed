" Jinja in SQL templates: its own regions, so an apostrophe in a {# comment #} or a quote
" inside {{ }} doesn't open a SQL string that runs to the end of the file.
syntax region sqlJinjaComment start=+{#+ end=+#}+ keepend containedin=ALL
syntax region sqlJinjaTag start=+{%+ end=+%}+ keepend containedin=ALL
syntax region sqlJinjaVar start=+{{+ end=+}}+ keepend containedin=ALL
highlight default link sqlJinjaComment Comment
highlight default link sqlJinjaTag PreProc
highlight default link sqlJinjaVar Identifier
