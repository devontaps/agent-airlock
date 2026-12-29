# colors.mk: the colors of the "make" help lists, shared by every Makefile in this project.
#
# In plain words: a help recipe starts with $(SET_COLORS), which fills three shell variables:
# $$bold (headings), $$cyan (target names) and $$reset. They stay empty when the output is not a
# terminal (a pipe, a file, CI) or when NO_COLOR is set, so the text is then plain.

SET_COLORS = bold=''; cyan=''; reset=''; \
	if [ -t 1 ] && [ -z "$$NO_COLOR" ]; then \
	  bold=$$(printf '\033[1m'); cyan=$$(printf '\033[36m'); reset=$$(printf '\033[0m'); \
	fi
