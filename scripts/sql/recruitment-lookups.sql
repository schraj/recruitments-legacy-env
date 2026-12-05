/*
  Lookup / reference data for the Recruitment DB. The repo ships NO data scripts, so every value here is
  reconstructed from literals in the code (file:line given). Values the code matches by name or ID MUST stay
  as-is; display-only ones are best guesses. Idempotent.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRAN;

/* MemberTypes - IDs are significant: enum MemberTypes, Recruitment.Core/Domain/Lookups.cs L276-283
   (CommitteeMember=1, CommitteeChair=2, FacultyMember=3, Reviewer=4; 0=AllCommittee is a query flag, not a row). */
SET IDENTITY_INSERT dbo.MemberTypes ON;
INSERT dbo.MemberTypes (MemberTypeID, MemberType)
SELECT v.id, v.name FROM (VALUES (1, N'Committee Member'), (2, N'Committee Chair'), (3, N'Faculty Member'), (4, N'Reviewer')) v(id, name)
WHERE NOT EXISTS (SELECT 1 FROM dbo.MemberTypes m WHERE m.MemberTypeID = v.id);
SET IDENTITY_INSERT dbo.MemberTypes OFF;

/* ChangeTypes - IDs significant: enum ChangeTypes, Lookups.cs L253-258 (Save=1, Delete=2, Update=3);
   used by Recruitment.Data/TrackingInterceptor.cs for the ChangeTracking audit rows. */
SET IDENTITY_INSERT dbo.ChangeTypes ON;
INSERT dbo.ChangeTypes (ChangeTypeID, ChangeType)
SELECT v.id, v.name FROM (VALUES (1, 'Save'), (2, 'Delete'), (3, 'Update')) v(id, name)
WHERE NOT EXISTS (SELECT 1 FROM dbo.ChangeTypes c WHERE c.ChangeTypeID = v.id);
SET IDENTITY_INSERT dbo.ChangeTypes OFF;

/* TrackingType - names significant: looked up by name in usp_InsertAccount ('Create', CreateScheema.sql L1147),
   usp_ResetPassword ('Reset', L1093), usp_ChangePassword ('Modify', L1183), usp_InsertBlankApplication ('Create', L424).
   AccountTracking.TrackingTypeID is NOT NULL, so applicant sign-up fails without 'Create'. */
INSERT dbo.TrackingType (TrackingType)
SELECT v.name FROM (VALUES (N'Create'), (N'Modify'), (N'Reset'), (N'Delete'), (N'Submit')) v(name)
WHERE NOT EXISTS (SELECT 1 FROM dbo.TrackingType t WHERE RTRIM(t.TrackingType) = v.name);

/* FileTypes - names significant (FileType column):
   JobDescription, SearchPlan     Authorized/PositionManagement.aspx.cs L79, L87
   FinalRecruitmentReport         Authorized/ClosePosition.aspx.cs L39
   LetterOfRec                    UploadReference.aspx.cs L23/L61, RecruitmentUploadService.cs
   Publication                    RecruitmentUploadService.cs L27, Applicant/App.aspx.cs L49
   CoverLetter, ResearchInterests, ExtensionInterests, TeachingInterests, Transcript, Resume, CV, Dissertation
                                  Applicant/App.aspx.cs L38-50 (STR_FileType_* / step switch L295-335)
   ApplicationFile is the flag read by GetAllByApplicationFileType. */
INSERT dbo.FileTypes (FileType, ApplicationFile)
SELECT v.name, v.appfile FROM (VALUES
    (N'JobDescription', 0), (N'SearchPlan', 0), (N'FinalRecruitmentReport', 0),
    (N'CV', 1), (N'Resume', 1), (N'CoverLetter', 1), (N'ResearchInterests', 1), (N'TeachingInterests', 1),
    (N'ExtensionInterests', 1), (N'Transcript', 1), (N'Dissertation', 1), (N'Publication', 1), (N'LetterOfRec', 1)
) v(name, appfile)
WHERE NOT EXISTS (SELECT 1 FROM dbo.FileTypes f WHERE f.FileType = v.name);

/* TemplateTypes - 'Reference' (PositionManagement.aspx.cs L95) and 'Unsolicited' (UnsolicitedReferences.aspx.cs L28)
   are looked up by name. IsEmailTemplate is read by TemplateTypeBLL.GetEmailTemplates; the two
   IsEmailTemplate=1 names are invented. */
INSERT dbo.TemplateTypes (TemplateType, IsEmailTemplate)
SELECT v.name, v.isEmail FROM (VALUES
    ('Reference', 0), ('Unsolicited', 0), ('Interview Invitation', 1), ('Application Status Update', 1)
) v(name, isEmail)
WHERE NOT EXISTS (SELECT 1 FROM dbo.TemplateTypes t WHERE t.TemplateType = v.name);

DECLARE @ttUnsol int = (SELECT TemplateTypeID FROM dbo.TemplateTypes WHERE TemplateType = 'Unsolicited');
DECLARE @ttInt   int = (SELECT TemplateTypeID FROM dbo.TemplateTypes WHERE TemplateType = 'Interview Invitation');
DECLARE @ttStat  int = (SELECT TemplateTypeID FROM dbo.TemplateTypes WHERE TemplateType = 'Application Status Update');
-- Tokens are the ones handled in Recruitment.Core/Abstractions/TemplateProcessing.cs L98-145.
IF NOT EXISTS (SELECT 1 FROM dbo.Templates WHERE TemplateTypeID = @ttUnsol)
    INSERT dbo.Templates (TemplateText, TemplateTypeID) VALUES (
     N'Dear {ReferenceName},<br/><br/>Thank you for your interest in supporting {ApplicantName} for {PositionTitle}. '
   + N'Please upload your letter using the link below.<br/>{UploadLink}<br/><br/>{PositionContact} ({PositionContactEmail})<br/>[SYNTHETIC TEMPLATE]', @ttUnsol);
IF NOT EXISTS (SELECT 1 FROM dbo.Templates WHERE TemplateTypeID = @ttInt)
    INSERT dbo.Templates (TemplateText, TemplateTypeID) VALUES (
     N'Dear {ApplicantName},<br/><br/>The search committee for {PositionTitle} ({PrimaryDepartment}) would like to invite you to interview. '
   + N'Please contact {PositionContact} at {PositionContactEmail}.<br/><br/>{Date}<br/>[SYNTHETIC TEMPLATE]', @ttInt);
IF NOT EXISTS (SELECT 1 FROM dbo.Templates WHERE TemplateTypeID = @ttStat)
    INSERT dbo.Templates (TemplateText, TemplateTypeID) VALUES (
     N'Dear {ApplicantName},<br/><br/>This is an update on your application for {PositionTitle}. Review began {ReviewDate}.<br/>[SYNTHETIC TEMPLATE]', @ttStat);

/* Gender - 'Male' is matched by name (InterimReport.ascx.cs L300). */
INSERT dbo.Gender (Gender)
SELECT v.name FROM (VALUES (N'Male'), (N'Female')) v(name)
WHERE NOT EXISTS (SELECT 1 FROM dbo.Gender g WHERE g.Gender = v.name);

/* Ethnicity - Ethnicity must equal the radio-button text in Applicant/App.aspx L825-856 (matched with
   GetUniqueByExample, App.aspx.cs L678); Category must be one of the five cases in Authorized/InterimReport.ascx.cs L235-. */
INSERT dbo.Ethnicity (Ethnicity, Category)
SELECT v.e, v.c FROM (VALUES
    (N'American Indian / Alaskan Native', N'American Indian'),
    (N'Chinese/Chinese-American', N'Asian/ Asian American'),
    (N'East Indian/Pakistani', N'Asian/ Asian American'),
    (N'Filipino/Pilipino', N'Asian/ Asian American'),
    (N'Japanese/Japanese-American', N'Asian/ Asian American'),
    (N'Other Asian ( including Far East Korea, Southeast Asian or Pacific Islands, Samoa)', N'Asian/ Asian American'),
    (N'Black/African-American', N'Black/ African American'),
    (N'Latin-American/Latino (including Cuban and Puerto Rican)', N'Chicano/ Latino/ Hispanic'),
    (N'Mexican/Mexican-American/Chicano', N'Chicano/ Latino/ Hispanic'),
    (N'Other Spanish/Spanish-American', N'Chicano/ Latino/ Hispanic'),
    (N'White/Caucasian (including the Middle East)', N'White')
) v(e, c)
WHERE NOT EXISTS (SELECT 1 FROM dbo.Ethnicity x WHERE x.Ethnicity = v.e);

/* RecruitmentSrc - names significant: Authorized/RecruitmentSources.ascx.cs L249-270 switch. */
INSERT dbo.RecruitmentSrc (RecruitmentSrc, AllowSpecify)
SELECT v.n, v.s FROM (VALUES
    (N'Publication Advertisement', 1), (N'Professional Organization', 1), (N'UC Davis Position Announcement', 0),
    (N'General Inquiry', 0), (N'Friend or Colleague', 0), (N'Other', 1)
) v(n, s)
WHERE NOT EXISTS (SELECT 1 FROM dbo.RecruitmentSrc r WHERE r.RecruitmentSrc = v.n);

/* DeptXTheme - 'ADNO' is required: PositionDetails.aspx.cs L20/L49 ThemeBLL.GetByID("ADNO") is the default theme.
   ThemeName is a CSS class in RecruitmentWeb/departmentstyles.css ("<FIS>style"). Other departments: 06-seed.sql. */
IF NOT EXISTS (SELECT 1 FROM dbo.DeptXTheme WHERE DepartmentFIS = 'ADNO')
    INSERT dbo.DeptXTheme (DepartmentFIS, ThemeName) VALUES ('ADNO', 'ADNOstyle');

COMMIT;

SELECT 'MemberTypes' AS tbl, COUNT(*) AS n FROM dbo.MemberTypes UNION ALL
SELECT 'ChangeTypes', COUNT(*) FROM dbo.ChangeTypes UNION ALL
SELECT 'TrackingType', COUNT(*) FROM dbo.TrackingType UNION ALL
SELECT 'FileTypes', COUNT(*) FROM dbo.FileTypes UNION ALL
SELECT 'TemplateTypes', COUNT(*) FROM dbo.TemplateTypes UNION ALL
SELECT 'Templates', COUNT(*) FROM dbo.Templates UNION ALL
SELECT 'Gender', COUNT(*) FROM dbo.Gender UNION ALL
SELECT 'Ethnicity', COUNT(*) FROM dbo.Ethnicity UNION ALL
SELECT 'RecruitmentSrc', COUNT(*) FROM dbo.RecruitmentSrc UNION ALL
SELECT 'DeptXTheme', COUNT(*) FROM dbo.DeptXTheme;
