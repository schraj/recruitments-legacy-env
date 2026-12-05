/*
  Fixes applied after Recruitment.Sql/Create Scripts/CreateScheema.sql (scripted 2011-01-31).
  Each one is a place where that script no longer matches the code. Idempotent.
*/
SET NOCOUNT ON;
GO
/* 1. vUsers lacks Email, but Recruitment.Core/Domain/User.hbm.xml L12 maps <property name="Email" column="Email"/>.
      Without it every NHibernate load of User fails
      with "Invalid column name 'Email'". Same shape as CreateScheema.sql L577-580 plus Email. */
CREATE OR ALTER VIEW dbo.vUsers
AS
SELECT UserID, FirstName, LastName, Email, EmployeeID, StudentID, UserImage, SID, Inactive, UserKey
FROM   CATBERT.dbo.Users AS Users;
GO
/* 2. usp_NotifyApplicants is a SQLCLR proc (EXTERNAL NAME [Recruitment.DB]..., CreateScheema.sql L934-938) from
      the Recruitment.DB project, normally run by SQL Agent (not available in Express). The app never calls it.
      Stub it so the object exists. */
CREATE OR ALTER PROCEDURE dbo.usp_NotifyApplicants
AS
BEGIN
    SET NOCOUNT ON;
    RAISERROR(N'usp_NotifyApplicants is a SQLCLR job proc in production; stubbed in this local environment.', 10, 1);
END
GO
/* 3. Not recreated (skipped by 03-database.ps1, unused by the app - no references in RecruitmentWeb/BLL/Data):
      usp_GetActivePositions, usp_GetPositionDetails, usp_InsertPosition, usp_UpdatePosition.
      They reference Positions.DepartmentFIS / HR_AreaCode, which no longer exist (Positions has
      PrimaryDepartmentFIS; departments moved to PosXDept), so CREATE fails with "Invalid column name". */
