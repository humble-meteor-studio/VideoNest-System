# The offline guide is the single source of truth for app entry pages.
# Only article and section IDs can become filenames.
guide_topics() {
    LC_ALL=C grep -Eo '<(article|h2) id="[a-z0-9-]+"' "$1" | cut -d '"' -f 2
}
