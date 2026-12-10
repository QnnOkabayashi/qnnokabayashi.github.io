load("//tools:rules.bzl", "expand_template", "literal_string", "markdown", "site_file", "template")

def blog_post(
        name,
        body,
        title,
        date = "",
        slug = "",
        redirect_from = "",
        template = "//site/templates:post",
        **kwargs):
    """Wraps a rendered body fragment in a post page, optional redirect, and index list item.

    Args:
        name: Target name (also the default URL slug). Produces the index `<li>` fragment
            carrying the post page and optional redirect via `SiteFilesInfo`.
        body: FragmentInfo/SiteFilesInfo label providing the post's `{{body}}` HTML.
        title: Post title.
        date: Publication date string (the last space-separated token is shown as the year).
        slug: Output filename stem under `/posts/<slug>.html`. Defaults to `name`.
        redirect_from: Optional legacy path stem that generates `/<redirect_from>/index.html`.
        template: Page shell template target. Defaults to `//site/templates:post`.
        **kwargs: Forwarded to the outer list-item `expand_template` target.
    """
    post_slug = slug or name
    filename = post_slug + ".html"
    year = date.split(" ")[-1] if date else ""

    page_args = {
        "body": body,
        "title": literal_string(title),
    }
    if date:
        page_args["date"] = literal_string(date)

    expand_template(
        name = name + "_page_html",
        template = template,
        args = page_args,
    )
    site_file(
        name = name + "_page",
        src = ":" + name + "_page_html",
        dest = "posts/" + filename,
    )

    data = [":" + name + "_page"]
    if redirect_from:
        expand_template(
            name = name + "_redirect_html",
            template = "//site/templates:redirect",
            args = {"file": literal_string(filename)},
        )
        site_file(
            name = name + "_redirect",
            src = ":" + name + "_redirect_html",
            dest = redirect_from + "/index.html",
        )
        data.append(":" + name + "_redirect")

    item_args = {
        "slug": literal_string(post_slug),
        "title": literal_string(title),
    }
    if year:
        item_args["year"] = literal_string(year)

    expand_template(
        name = name,
        template = "//site/templates:post_item",
        data = data,
        args = item_args,
        **kwargs
    )

def md_post(name, src, title, date, slug = "", redirect_from = "", args = {}, **kwargs):
    """Defines a blog post from a Markdown file, expanding optional embedded `args` first.

    Args:
        name: Target name and default slug.
        src: Source `.md` file label.
        title: Post title.
        date: Publication date string.
        slug: Output filename stem under `/posts/<slug>.html`. Defaults to `name`.
        redirect_from: Optional legacy path stem for `/<redirect_from>/index.html`.
        args: Dict mapping `{{param}}` names in `src` to FragmentInfo targets or lists.
        **kwargs: Forwarded to `blog_post`.
    """
    body_src = src
    if args:
        template(
            name = name + "_md_template",
            src = src,
            params = [k + "*" if type(v) == "list" else k for k, v in args.items()],
        )
        expand_template(
            name = name + "_md",
            template = ":" + name + "_md_template",
            args = args,
        )
        body_src = ":" + name + "_md"

    markdown(
        name = name + "_body",
        src = body_src,
    )
    blog_post(
        name = name,
        body = ":" + name + "_body",
        title = title,
        date = date,
        slug = slug,
        redirect_from = redirect_from,
        **kwargs
    )

def post_section(name, title, posts = [], **kwargs):
    """Renders an index page section (`<h2>` + `<ul>`) from an ordered list of posts.

    Args:
        name: Target name.
        title: Section heading text.
        posts: Ordered list of `blog_post` / `md_post` target labels.
        **kwargs: Forwarded to `expand_template`.
    """
    expand_template(
        name = name,
        template = "//site/templates:section",
        args = {
            "title": literal_string(title),
            "items": posts,
        },
        **kwargs
    )
