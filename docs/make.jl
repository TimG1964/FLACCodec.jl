# julia --project=docs -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'; julia --project=docs docs/make.jl
using Documenter, FLACCodec
DocMeta.setdocmeta!(FLACCodec, :DocTestSetup, :(using FLACCodec); recursive=true)
makedocs(; modules=[FLACCodec], sitename="FLACCodec.jl", authors="Tim Gebbels", remotes=nothing, checkdocs=:public, build=get(ENV, "FLACCODEC_DOCS_BUILD", "build"),
    format=Documenter.HTML(; prettyurls=get(ENV, "CI", "false") == "true", edit_link=nothing, repolink="https://github.com/TimG1964/FLACCodec.jl"),
    pages=["Guide" => "index.md", "API" => "api.md", "Conformance" => "conformance.md", "Benchmarks" => "benchmarks.md"])
get(ENV, "CI", "false") == "true" && deploydocs(; repo="github.com/TimG1964/FLACCodec.jl", push_preview=false)
