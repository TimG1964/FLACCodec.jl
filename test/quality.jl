using Aqua, JET, Documenter
@testset "package quality" begin
    Aqua.test_all(PureFLAC)
    @testset "JET" begin
        JET.report_package(PureFLAC; target_modules=(PureFLAC,), toplevel_logger=nothing) |> r -> (isempty(JET.get_reports(r)) || show(r); @test isempty(JET.get_reports(r)))
    end
    DocMeta.setdocmeta!(PureFLAC, :DocTestSetup, :(using PureFLAC); recursive=true)
    doctest(PureFLAC)
end
