BlogWidgetInfo = provider(
    fields = ["name", "files", "head_html", "body_html"],
)

BlogPostInfo = provider(
    fields = ["slug", "html", "title", "date", "redirect_from", "widgets"],
)

PostSectionInfo = provider(
    fields = ["title", "posts"],
)

def _html_post_impl(ctx):
    slug = ctx.attr.slug or ctx.label.name
    out = ctx.actions.declare_file(slug + ".html")

    args = ctx.actions.args()
    args.add(ctx.file._template)
    args.add(ctx.file.src)
    args.add(out)

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [args],
        inputs = [ctx.file._template, ctx.file.src],
        outputs = [out],
        mnemonic = "RenderPost",
    )

    return [
        DefaultInfo(files = depset([out])),
        BlogPostInfo(
            slug = slug,
            html = out,
            title = ctx.attr.title or None,
            date = ctx.attr.date or None,
            redirect_from = ctx.attr.redirect_from or None,
            widgets = depset([d[BlogWidgetInfo] for d in ctx.attr.deps]),
        ),
    ]

html_post = rule(
    implementation = _html_post_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".html"], mandatory = True),
        "title": attr.string(),
        "date": attr.string(),
        "slug": attr.string(),
        "redirect_from": attr.string(),
        "deps": attr.label_list(providers = [BlogWidgetInfo]),
        "_template": attr.label(
            default = "//site:post.html",
            allow_single_file = True,
        ),
        "_renderer": attr.label(
            default = "//tools:render_html",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _md_post_impl(ctx):
    slug = ctx.attr.slug or ctx.label.name
    out = ctx.actions.declare_file(slug + ".html")

    args = ctx.actions.args()
    args.add(ctx.file._template)
    args.add(ctx.file.src)
    args.add(out)
    args.add(ctx.attr.title)
    args.add(ctx.attr.date)

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [args],
        inputs = [ctx.file._template, ctx.file.src],
        outputs = [out],
        mnemonic = "RenderPost",
    )

    return [
        DefaultInfo(files = depset([out])),
        BlogPostInfo(
            slug = slug,
            html = out,
            title = ctx.attr.title,
            date = ctx.attr.date,
            redirect_from = ctx.attr.redirect_from or None,
            widgets = depset([d[BlogWidgetInfo] for d in ctx.attr.deps]),
        ),
    ]

md_post = rule(
    implementation = _md_post_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".md"], mandatory = True),
        "title": attr.string(mandatory = True),
        "date": attr.string(mandatory = True),
        "slug": attr.string(),
        "redirect_from": attr.string(),
        "deps": attr.label_list(providers = [BlogWidgetInfo]),
        "_template": attr.label(
            default = "//site:post.html",
            allow_single_file = True,
        ),
        "_renderer": attr.label(
            default = "//tools:render_md",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _post_section_impl(ctx):
    posts = [p[BlogPostInfo] for p in ctx.attr.posts]
    return [
        DefaultInfo(files = depset([p.html for p in posts])),
        PostSectionInfo(
            title = ctx.attr.title,
            posts = posts,
        ),
    ]

post_section = rule(
    implementation = _post_section_impl,
    attrs = {
        "title": attr.string(mandatory = True),
        "posts": attr.label_list(providers = [BlogPostInfo]),
    },
)

def _esc_html(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

def _render_sections(sections):
    blocks = []
    for section in sections:
        heading = "    <h2>{}</h2>".format(_esc_html(section.title))
        if not section.posts:
            blocks.append(heading + "\n    <p>There's nothing here yet.</p>")
        else:
            items = []
            for p in section.posts:
                year_html = ' <span class="muted">{}</span>'.format(p.date.split(" ")[-1]) if p.date else ""
                items.append(
                    '      <li><a href="posts/{slug}.html">{title}</a>{year}</li>'.format(
                        slug = p.slug,
                        title = _esc_html(p.title or p.slug),
                        year = year_html,
                    ),
                )
            blocks.append(heading + "\n    <ul>\n" + "\n".join(items) + "\n    </ul>")
    return "\n\n".join(blocks)

def _blog_site_impl(ctx):
    out_dir = ctx.actions.declare_directory(ctx.label.name)
    sections = [s[PostSectionInfo] for s in ctx.attr.sections]

    rendered_index = ctx.actions.declare_file(ctx.label.name + "_index.html")
    ctx.actions.expand_template(
        template = ctx.file.index,
        output = rendered_index,
        substitutions = {"{{sections}}": _render_sections(sections)},
    )

    inputs = [rendered_index, ctx.file.style]
    media_files = ctx.files.media
    inputs.extend(media_files)

    cmds = [
        "set -e",
        'OUT="{}"'.format(out_dir.path),
        'mkdir -p "$OUT/posts"',
        'cp "{}" "$OUT/index.html"'.format(rendered_index.path),
        'cp "{}" "$OUT/style.css"'.format(ctx.file.style.path),
    ]

    if ctx.file.favicon:
        inputs.append(ctx.file.favicon)
        cmds.append('cp "{}" "$OUT/{}"'.format(ctx.file.favicon.path, ctx.file.favicon.basename))

    if media_files:
        cmds.append('mkdir -p "$OUT/media"')
        for m in media_files:
            cmds.append('cp "{}" "$OUT/media/{}"'.format(m.path, m.basename))

    for section in sections:
        for info in section.posts:
            inputs.append(info.html)
            filename = info.slug + ".html"
            cmds.append('cp "{}" "$OUT/posts/{}"'.format(info.html.path, filename))
            if info.redirect_from:
                redir = ctx.actions.declare_file("redirects/{}/index.html".format(info.redirect_from))
                ctx.actions.write(
                    output = redir,
                    content = (
                        "<!doctype html>\n"
                        + '<meta charset="utf-8">\n'
                        + '<link rel="canonical" href="/posts/{}">\n'.format(filename)
                        + '<meta http-equiv="refresh" content="0; url=../posts/{}">\n'.format(filename)
                        + '<a href="../posts/{}">Redirecting…</a>\n'.format(filename)
                    ),
                )
                inputs.append(redir)
                cmds.append(
                    'mkdir -p "$OUT/{r}" && cp "{src}" "$OUT/{r}/index.html"'.format(
                        r = info.redirect_from,
                        src = redir.path,
                    ),
                )

    ctx.actions.run_shell(
        inputs = inputs,
        outputs = [out_dir],
        command = "\n".join(cmds),
        mnemonic = "BundleBlogSite",
    )

    return [DefaultInfo(files = depset([out_dir]))]

blog_site = rule(
    implementation = _blog_site_impl,
    attrs = {
        "index": attr.label(allow_single_file = [".html"], mandatory = True),
        "style": attr.label(allow_single_file = [".css"], mandatory = True),
        "favicon": attr.label(allow_single_file = [".svg", ".ico", ".png"]),
        "media": attr.label_list(allow_files = True),
        "sections": attr.label_list(providers = [PostSectionInfo], mandatory = True),
    },
)
