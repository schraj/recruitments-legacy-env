/*
  Removes the SYNTHETIC scenario created by 06-seed.sql (and anything testers attached to those positions or
  applicant accounts). Lookups and CATBERT are untouched. Run via 06-seed.ps1 -Reset.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRAN;

DECLARE @pos TABLE (PositionID int PRIMARY KEY, TemplateID int, DescriptionFile int, SearchPlanFile int, FinalFile int);
INSERT @pos SELECT PositionID, TemplateID, DescriptionFile, SearchPlanFile, FinalRecruitmentReportFile FROM dbo.Positions WHERE PositionNumber LIKE 'SYN-%';

DECLARE @acct TABLE (AccountID int PRIMARY KEY);
INSERT @acct SELECT AccountID FROM dbo.Accounts WHERE Email LIKE '%.applicant@example.com';

DECLARE @app TABLE (ApplicationID int PRIMARY KEY);
INSERT @app SELECT a.ApplicationID FROM dbo.Applications a
WHERE a.PositionID IN (SELECT PositionID FROM @pos)
   OR a.ProfileID IN (SELECT p.ProfileID FROM dbo.Profiles p WHERE p.AccountID IN (SELECT AccountID FROM @acct));

DECLARE @ref TABLE (ReferenceID int PRIMARY KEY, FileID int);
INSERT @ref SELECT ReferenceID, ReferenceFileID FROM dbo.[References] WHERE ApplicationID IN (SELECT ApplicationID FROM @app);

DECLARE @files TABLE (FileID int PRIMARY KEY);
INSERT @files SELECT FileID FROM dbo.ApplicationFiles WHERE ApplicationID IN (SELECT ApplicationID FROM @app)
UNION SELECT FileID FROM @ref WHERE FileID IS NOT NULL
UNION SELECT FileID FROM dbo.RefFiles WHERE ReferenceID IN (SELECT ReferenceID FROM @ref)
UNION SELECT DescriptionFile FROM @pos
UNION SELECT SearchPlanFile FROM @pos WHERE SearchPlanFile IS NOT NULL
UNION SELECT FinalFile FROM @pos WHERE FinalFile IS NOT NULL
UNION SELECT FileID FROM dbo.Files WHERE CAST(Description AS nvarchar(100)) = N'SYNTHETIC seed file';

-- report physical files to delete (06-seed.ps1 reads this)
SELECT 'FILE|' + CAST(FileID AS varchar(20)) FROM @files;

DELETE FROM dbo.SurveyXRecruitmentSrc WHERE SurveyID IN (SELECT SurveyID FROM dbo.Survey WHERE ApplicationID IN (SELECT ApplicationID FROM @app));
DELETE FROM dbo.SurveyTracking       WHERE SurveyID IN (SELECT SurveyID FROM dbo.Survey WHERE ApplicationID IN (SELECT ApplicationID FROM @app));
DELETE FROM dbo.Survey               WHERE ApplicationID IN (SELECT ApplicationID FROM @app);
DELETE FROM dbo.RefFiles             WHERE ReferenceID IN (SELECT ReferenceID FROM @ref);
DELETE FROM dbo.ReferenceTracking    WHERE ReferenceID IN (SELECT ReferenceID FROM @ref);
DELETE FROM dbo.[References]         WHERE ReferenceID IN (SELECT ReferenceID FROM @ref);
DELETE FROM dbo.ApplicationFiles     WHERE ApplicationID IN (SELECT ApplicationID FROM @app);
DELETE FROM dbo.ApplicationTracking  WHERE ApplicationID IN (SELECT ApplicationID FROM @app);
DELETE FROM dbo.CurrentPosition      WHERE ApplicationID IN (SELECT ApplicationID FROM @app);
DELETE FROM dbo.Education            WHERE ApplicationID IN (SELECT ApplicationID FROM @app);
DELETE FROM dbo.Applications         WHERE ApplicationID IN (SELECT ApplicationID FROM @app);
DELETE FROM dbo.Profiles             WHERE AccountID IN (SELECT AccountID FROM @acct);
DELETE FROM dbo.AccountTracking      WHERE AccountID IN (SELECT AccountID FROM @acct);
DELETE FROM dbo.Accounts             WHERE AccountID IN (SELECT AccountID FROM @acct);
DELETE FROM dbo.PositionCommittee    WHERE PositionID IN (SELECT PositionID FROM @pos);
DELETE FROM dbo.PosXDept             WHERE PositionID IN (SELECT PositionID FROM @pos);
DELETE FROM dbo.PosXFileTypes        WHERE PositionID IN (SELECT PositionID FROM @pos);
DELETE FROM dbo.PosXSteps            WHERE PositionID IN (SELECT PositionID FROM @pos);
DELETE FROM dbo.PositionTracking     WHERE PositionID IN (SELECT PositionID FROM @pos);
DELETE FROM dbo.Positions            WHERE PositionID IN (SELECT PositionID FROM @pos);
DELETE FROM dbo.Templates            WHERE TemplateID IN (SELECT TemplateID FROM @pos);
DELETE FROM dbo.Files                WHERE FileID IN (SELECT FileID FROM @files);
DELETE FROM dbo.DepartmentMembers
WHERE LoginID IN (N'chair01', N'comm01', N'comm02', N'fac01', N'rev01')
  AND DepartmentMemberID NOT IN (SELECT DepartmentMemberID FROM dbo.PositionCommittee);

COMMIT;
PRINT 'Synthetic scenario removed.';
