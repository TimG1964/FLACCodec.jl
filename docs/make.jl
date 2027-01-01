# julia --project=docs -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'; julia --project=docs docs/make.jl
using Documenter, PureFLAC
DocMeta.setdocmeta!(PureFLAC, :DocTestSetup, :(using PureFLAC); recursive=true)
makedocs(; modules=[PureFLAC], sitename="PureFLAC.jl", authors="Tim Gebbels", remotes=nothing, checkdocs=:public, build=get(ENV, "PUREFLAC_DOCS_BUILD", "build"),
    format=Documenter.HTML(; prettyurls=get(ENV, "CI", "false") == "true", edit_link=nothing),
    pages=["Guide" => "index.md", "API" => "api.md", "Conformance" => "conformance.md", "Benchmarks" => "benchmarks.md"])
get(ENV, "CI", "false") == "true" && deploydocs(; repo="github.com/TimG1964/PureFLAC.jl", push_preview=false)
