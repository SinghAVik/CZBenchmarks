import pandas as pd
from cytozip.array import array2cz

def cutHead(targetFile, targetFlag, newfileName):
    dataframe = pd.read_table(targetFile, header=None, names=range(146), nrows=100)

    flagMask = dataframe.iloc[:, 0].astype(str).str.startswith(targetFlag)
    flagIndices = flagMask[flagMask].index

    if len(flagIndices) == 0:
        raise ValueError("Flag not found in first column")

    subset = dataframe[flagMask].copy()
    subset.iloc[:, 0] = renameRepeats(subset.iloc[:, 0].astype(str))

    subset = subset.set_index(0).T
    subset.to_csv(newfileName, sep="\t", index=False, header=True)

def addVals(targetFile, headPath, targetCols, targetSamples):
    refreceFile = pd.read_csv(headPath, sep="\t", usecols=['!Sample_geo_accession', '!Sample_description'], dtype=str).set_index("!Sample_geo_accession")

    keepCols = ["TargetID"]
    newNames = {}
    for sample in targetSamples:
        arrayName = refreceFile.loc[sample, '!Sample_description']
        for field in targetCols:
            keepCols.append(arrayName + "." + field)
            newNames[arrayName + "." + field] = sample + "." + field

    dataframe = pd.read_csv(targetFile, sep="\t", usecols=keepCols, index_col="TargetID")
    dataframe = dataframe.rename(columns=newNames)
    dataframe.index.name = "probe_id"
    return dataframe


def processManifest(targetFile, targetCols):
    dataframe = pd.read_csv(targetFile, usecols=targetCols, dtype=str)
    dataframe = dataframe[targetCols]
    dataframe.columns = ["probe_id", "chrom", "pos", "strand", "design"]

    dataframe = dataframe.dropna(subset=['pos'])

    dataframe['chrom'] = "chr" + dataframe['chrom']
    dataframe['pos'] = dataframe['pos'].astype(int)
    dataframe['strand'] = dataframe['strand'].map({"F": "+", "R": "-"})
    return dataframe

def convert(matrix, manifest, additonalVals):
    for i in range(len(matrix.columns)):
        sampleId = matrix.columns[i]

        matrixData = pd.DataFrame({"sample_id": sampleId, "probe_id": matrix.index, "beta": matrix[sampleId]})
        pvalCol = additonalVals[sampleId + ".Detection Pval"].rename("pval")

        df = pd.merge(left=matrixData, right=pvalCol, left_on="probe_id", right_index=True, how="inner")

        array2cz(df, manifest, "cz/samples", output_reference="cz/hm450_probes.cz" if i == 0 else None, value_cols=("beta", "pval"), sort_col="pos", overwrite=True)


def renameRepeats(ds):
    if ds.is_unique:
        return ds
    counts = ds.groupby(ds).cumcount()
    ds = ds.astype(str)
    mask = counts > 0
    ds[mask] = ds[mask] + "_" + counts[mask].astype(str)
    return ds

seriesMatrix= pd.read_csv(
    "raw/GSE41826_series_matrix.txt.gz",
    sep="\t",
    comment="!", #ignore all ! lines, the remaning non-value line is turned into the header
    index_col=0
)

cols = ["Name", "CHR", "MAPINFO", "Strand", "Infinium_Design_Type"]

manifest = processManifest("raw/GPL13534_assay.csv.gz", cols)
keep = manifest['probe_id'].isin(seriesMatrix.index)
manifest = manifest[keep] #only take the cells which are in the test matrix, remove others
# manifest.to_csv("cz/manifest_cols.tsv", sep="\t", index=False, header=True)

seriesMatrix = seriesMatrix[seriesMatrix.index.isin(manifest['probe_id'])]

cutHead("raw/GSE41826_series_matrix.txt.gz", "!Sample_", "cz/sample_sheet.tsv")

pvals = addVals("raw/GSE41826_FinalReport_zkaminsky_CETStrimmed.txt.gz", "cz/sample_sheet.tsv", ["Detection Pval"], seriesMatrix.columns)

convert(seriesMatrix, manifest, pvals)
