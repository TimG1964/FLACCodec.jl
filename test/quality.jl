using Aqua, JET, Documenter
@testset "package quality" begin
    Aqua.test_all(FLACCodec)
    @testset "JET" begin
        JET.report_package(FLACCodec; target_modules=(FLACCodec,), toplevel_logger=nothing) |> r -> (isempty(JET.get_reports(r)) || show(r); @test isempty(JET.get_reports(r)))
    end
    DocMeta.setdocmeta!(FLACCodec, :DocTestSetup, :(using FLACCodec); recursive=true)
    doctest(FLACCodec)
end
